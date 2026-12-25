use framework "Foundation"
use framework "AppKit"
use scripting additions

-- Install only the expected vendor-signed desktop app; never touch profiles.
-- No shell evaluation, administrator credentials, or profile-folder access.
on run inputs
    if (count of inputs) is 1 and (item 1 of inputs) is "check" then return "claude-launcher-bridge-1"
    if (count of inputs) > 0 and (item 1 of inputs) is "metadata" then
        if (count of inputs) is not 3 then error "Invalid app metadata request."
        return my appMetadata(item 2 of inputs, item 3 of inputs)
    end if
    if (count of inputs) > 0 and ((item 1 of inputs) is "copy-app" or (item 1 of inputs) is "migrate-profile") then
        if (count of inputs) is not 5 then error "Invalid profile app copy request."
        set source to item 2 of inputs
        set target to item 3 of inputs
        set provider to item 4 of inputs
        set profileOwner to item 5 of inputs
        if provider is not "claude" and provider is not "codex" then error "Unknown app provider."
        my validateTarget(source)
        my validateInstallationTarget(target)
        my validateOwner(profileOwner)
        if target does not start with ("/Applications/pt-" & provider & "-") then error "Choose a PT profile app location."
        if (item 1 of inputs) is "migrate-profile" then
            my validateLegacySource(source, provider, profileOwner)
            my migrateProviderApp(source, target, provider, profileOwner)
            return "installed"
        end if
        if (current application's NSFileManager's defaultManager()'s fileExistsAtPath:target) as boolean then
            my adoptUntagged(target, profileOwner, provider)
            my requireOwner(target, profileOwner)
            my verifyProviderApp(target, "", provider)
            return "installed"
        end if
        set appVersion to my installationVersion(source, provider)
        my verifyOnce(source, appVersion, provider)
        my installProviderApp(source, target, appVersion, (current application's NSUUID's UUID()'s UUIDString()) as text, provider, profileOwner)
        return "installed"
    end if
    if (count of inputs) > 0 and (item 1 of inputs) is "migrate-base" then
        if (count of inputs) is not 4 then error "Invalid app migration request."
        set source to item 2 of inputs
        set target to item 3 of inputs
        set provider to item 4 of inputs
        if provider is not "claude" and provider is not "codex" then error "Unknown app provider."
        my validateLegacySource(source, provider, "")
        if target is not ("/Applications/pt-" & provider & ".app") then error "Invalid managed app location."
        my migrateProviderApp(source, target, provider, "")
        return "installed"
    end if
    -- verify-prepared always checks the whole prepared app. assess-prepared runs
    -- before a batch of installs and only needs this build's Gatekeeper
    -- assessment to be current: every staged copy gets its own signature check.
    if (count of inputs) > 0 and ((item 1 of inputs) is "verify-prepared" or (item 1 of inputs) is "assess-prepared") then
        if (count of inputs) is not 4 then error "Invalid prepared app check."
        set source to item 2 of inputs
        set expectedVersion to item 3 of inputs
        set provider to item 4 of inputs
        if provider is not "claude" and provider is not "codex" then error "Unknown app provider."
        my validateTarget(source)
        if (item 1 of inputs) is "assess-prepared" then
            if my isVerified(my verificationKey(source, expectedVersion, provider)) then return "verified"
        end if
        my verifyOnce(source, expectedVersion, provider)
        return "verified"
    end if
    -- This operation is called only by an explicit Install/Update action.
    -- The optional PID, start time and path are a one-use close authorization.
    if (count of inputs) > 0 and (item 1 of inputs) is "install-prepared" then
        if (count of inputs) is not 6 and (count of inputs) is not 9 then error "Invalid prepared update request."
        set source to item 2 of inputs
        set target to item 3 of inputs
        set expectedVersion to item 4 of inputs
        set provider to item 5 of inputs
        set profileOwner to item 6 of inputs
        if provider is not "claude" and provider is not "codex" then error "Unknown app provider."
        my validateTarget(source)
        my validateInstallationTarget(target)
        -- The complete staged copy is verified below before any process can close.
        if profileOwner is "" then set profileOwner to my readOwner(target)
        set closeRequest to {}
        if (count of inputs) is 9 then set closeRequest to items 7 thru 9 of inputs
        my replaceProviderApp(source, target, expectedVersion, (current application's NSUUID's UUID()'s UUIDString()) as text, provider, profileOwner, closeRequest)
        return "installed"
    end if
    if (count of inputs) > 0 and (item 1 of inputs) is "install-codex" then
        if (count of inputs) is not 4 and (count of inputs) is not 5 then error "Invalid Codex installation request."
        set source to item 2 of inputs
        set expectedBuild to item 3 of inputs
        set target to item 4 of inputs
        if source does not start with "/" or source does not end with ".app" then error "Choose a verified Codex app."
        if expectedBuild is "" or (count of expectedBuild) > 12 then error "Invalid Codex build."
        repeat with c in characters of expectedBuild
            if "0123456789" does not contain (c as text) then error "Invalid Codex build."
        end repeat
        my validateInstallationTarget(target)
        my verifyCodex(source, expectedBuild)
        set profileOwner to my readOwner(target)
        if (count of inputs) is 5 then set profileOwner to item 5 of inputs
        my installProviderApp(source, target, expectedBuild, (current application's NSUUID's UUID()'s UUIDString()) as text, "codex", profileOwner)
        return "installed"
    end if
    if (count of inputs) < 4 then error "Invalid Claude installation request."
    set operation to item 1 of inputs
    if operation is not "inspect" and operation is not "install" then error "Unknown installation operation."
    if operation is "inspect" and (count of inputs) is not 4 then error "Invalid inspection request."
    if operation is "install" and (count of inputs) is not 5 and (count of inputs) is not 6 then error "Invalid installation request."
    if operation is "install" then my validateInstallationTarget(item 5 of inputs)
    set imagePath to item 2 of inputs
    set expectedVersion to item 3 of inputs
    set expectedHash to item 4 of inputs
    if imagePath does not start with "/" or imagePath does not end with ".dmg" then error "Choose an official Claude disk image."
    if (count of expectedHash) is not 64 then error "The download checksum is invalid."
    repeat with c in characters of expectedHash
        if "0123456789abcdef" does not contain (c as text) then error "The download checksum is invalid."
    end repeat
    if expectedVersion is "" or (count of expectedVersion) > 40 then error "The Claude version is invalid."
    repeat with c in characters of expectedVersion
        if "0123456789." does not contain (c as text) then error "The Claude version is invalid."
    end repeat
    set fm to current application's NSFileManager's defaultManager()
    set imageURL to current application's NSURL's fileURLWithPath:imagePath
    set actualHash to my runTool("/usr/bin/shasum", {"-a", "256", imagePath})
    if actualHash does not start with (expectedHash & " ") then error "Claude’s download changed. Download it again before installing."
    set uniqueID to (current application's NSUUID's UUID()'s UUIDString()) as text
    set temporaryRoot to imageURL's URLByDeletingLastPathComponent()
    set scratch to (temporaryRoot's URLByResolvingSymlinksInPath()'s |path|() as text) & "/ClaudeLauncher-" & uniqueID
    set mountPath to scratch & "/Image"
    my makeFolder(mountPath)
    set mounted to false
    try
        my runTool("/usr/bin/hdiutil", {"attach", "-readonly", "-nobrowse", "-noautoopen", "-mountpoint", mountPath, imagePath})
        set mounted to true
        set source to mountPath & "/Claude.app"
        if operation is "inspect" then
            -- The unpacked copy below gets the full check; reading the image
            -- twice would only repeat it.
            if my installationVersion(source, "claude") is not expectedVersion then error "Claude’s downloaded version does not match. Download it again."
        else
            my verifyApp(source, expectedVersion)
        end if
        if operation is "inspect" then
            -- Unpack once during the download, while every profile keeps running.
            set prepared to (temporaryRoot's |path|() as text) & "/Prepared/Claude.app"
            my makeFolder((temporaryRoot's |path|() as text) & "/Prepared")
            set {ok, failure} to fm's copyItemAtPath:source toPath:prepared |error|:(reference)
            if not (ok as boolean) then error (failure's localizedDescription() as text)
            my verifyApp(prepared, expectedVersion)
            my rememberVerified(my verificationKey(prepared, expectedVersion, "claude"))
        end if
        if operation is "install" then
            set target to item 5 of inputs
            my validateTarget(target)
            set profileOwner to my readOwner(target)
            if (count of inputs) is 6 then set profileOwner to item 6 of inputs
            my installProviderApp(source, target, expectedVersion, uniqueID, "claude", profileOwner)
        end if
        my runTool("/usr/bin/hdiutil", {"detach", mountPath})
        set mounted to false
        fm's removeItemAtPath:scratch |error|:(missing value)
        if operation is "inspect" then return "verified"
        return "installed"
    on error reason number errorNumber
        if mounted then
            try
                my runTool("/usr/bin/hdiutil", {"detach", mountPath})
                set mounted to false
            end try
        end if
        if not mounted then fm's removeItemAtPath:scratch |error|:(missing value)
        error reason number errorNumber
    end try
end run

on makeFolder(folderPath)
    set {ok, failure} to current application's NSFileManager's defaultManager()'s createDirectoryAtPath:folderPath withIntermediateDirectories:true attributes:(missing value) |error|:(reference)
    if not (ok as boolean) then error (failure's localizedDescription() as text)
end makeFolder

on validateTarget(target)
    if target does not start with "/" or target does not end with ".app" or target starts with "/Volumes/" then error "The app location is unavailable."
    set targetURL to current application's NSURL's fileURLWithPath:target
    if (targetURL's URLByResolvingSymlinksInPath()'s |path|() as text) is not (targetURL's URLByStandardizingPath()'s |path|() as text) then error "Use the actual app location, not a link."
end validateTarget

on validateInstallationTarget(target)
    my validateTarget(target)
    set parentPath to ((current application's NSURL's fileURLWithPath:target)'s URLByDeletingLastPathComponent()'s |path|()) as text
    if parentPath is not "/Applications" then error "Apps must be installed directly in /Applications."
end validateInstallationTarget

on validateOwner(profileOwner)
    set parts to (current application's NSString's stringWithString:profileOwner)'s componentsSeparatedByString:":"
    if (parts's |count|()) as integer is not 2 then error "Invalid profile app identity."
    set profileID to current application's NSUUID's alloc()'s initWithUUIDString:(parts's objectAtIndex:1)
    if profileID is missing value then error "Invalid profile app identity."
    set userID to (current application's NSString's stringWithString:(my runTool("/usr/bin/id", {"-u"})))'s stringByTrimmingCharactersInSet:(current application's NSCharacterSet's whitespaceAndNewlineCharacterSet())
    if (parts's objectAtIndex:0) as text is not (userID as text) then error "This profile app belongs to another Mac user."
end validateOwner

on readOwner(appPath)
    try
        set value to my runTool("/usr/bin/xattr", {"-p", "com.picktek.pt-launcher.profile-owner", appPath})
        return ((current application's NSString's stringWithString:value)'s stringByTrimmingCharactersInSet:(current application's NSCharacterSet's whitespaceAndNewlineCharacterSet())) as text
    on error
        return ""
    end try
end readOwner

-- A vendor update or restore can drop the directory attribute. A verified
-- vendor app at this profile's own saved filename is re-tagged; an app tagged
-- for anyone else is never changed.
on adoptUntagged(appPath, profileOwner, provider)
    if profileOwner is "" or my readOwner(appPath) is not "" then return
    my verifyProviderApp(appPath, "", provider)
    my runTool("/usr/bin/xattr", {"-w", "com.picktek.pt-launcher.profile-owner", profileOwner, appPath})
end adoptUntagged

on requireOwner(appPath, profileOwner)
    if my readOwner(appPath) is not profileOwner then error "Another app already uses this filename. It has been left unchanged."
end requireOwner

on validateLegacySource(source, provider, profileOwner)
    my validateTarget(source)
    set appName to "Claude.app"
    if provider is "codex" then set appName to "Codex.app"
    set suffix to "/Applications/" & appName
    if profileOwner is not "" then
        my validateOwner(profileOwner)
        set parts to (current application's NSString's stringWithString:profileOwner)'s componentsSeparatedByString:":"
        set profileID to (parts's objectAtIndex:1) as text
        set suffix to "/Applications/Profiles/" & profileID & "/" & appName
    end if
    ignoring case
        if source does not end with ("/_pt/" & provider & suffix) and source does not end with ("/_" & provider & "_launcher" & suffix) then error "Only PT’s old library app copies can be moved."
    end ignoring
end validateLegacySource

on migrateProviderApp(source, target, provider, profileOwner)
    my validateInstallationTarget(target)
    my requireClosed(provider, source)
    set sourceVersion to my verifyProviderApp(source, "", provider)
    set fm to current application's NSFileManager's defaultManager()
    if (fm's fileExistsAtPath:target) as boolean then
        if profileOwner is not "" then
            my adoptUntagged(target, profileOwner, provider)
            my requireOwner(target, profileOwner)
        end if
    end if
    my installProviderApp(source, target, sourceVersion, (current application's NSUUID's UUID()'s UUIDString()) as text, provider, profileOwner)
    -- A failed cleanup leaves the verified destination and source for retry.
    -- Recheck the source after the copy, before removing only its app bundle.
    my requireClosed(provider, source)
    my verifyProviderApp(source, sourceVersion, provider)
    set {removed, failure} to fm's removeItemAtPath:source |error|:(reference)
    if not (removed as boolean) then error "The app is ready in Applications, but its old copy could not be removed: " & (failure's localizedDescription() as text)
end migrateProviderApp

-- Narrow read-only access for registered copies outside the app sandbox.
on appMetadata(appPath, provider)
    my validateTarget(appPath)
    set identifier to "com.anthropic.claudefordesktop"
    if provider is "codex" then
        set identifier to "com.openai.codex"
    else if provider is not "claude" then
        error "Unknown app provider."
    end if
    set metadata to current application's NSDictionary's dictionaryWithContentsOfFile:(appPath & "/Contents/Info.plist")
    if metadata is missing value then error "The app metadata cannot be read."
    if (metadata's objectForKey:"CFBundleIdentifier") as text is not identifier then error "The app does not match this provider."
    set executableName to (metadata's objectForKey:"CFBundleExecutable") as text
    if executableName is "" or executableName is "." or executableName is ".." or executableName contains "/" then error "Invalid app executable."
    set executablePath to appPath & "/Contents/MacOS/" & executableName
    set fm to current application's NSFileManager's defaultManager()
    set attributes to fm's attributesOfItemAtPath:executablePath |error|:(missing value)
    if attributes is missing value then error "The app executable cannot be read."
    if (attributes's objectForKey:(current application's NSFileType)) as text is not (current application's NSFileTypeRegular as text) then error "Invalid app executable."
    if not (fm's isExecutableFileAtPath:executablePath) as boolean then error "The app executable cannot be run."
    set payloadObject to current application's NSMutableDictionary's dictionary()
    payloadObject's setObject:(metadata's objectForKey:"CFBundleShortVersionString") forKey:"version"
    set buildNumber to metadata's objectForKey:"CFBundleVersion"
    if buildNumber is not missing value then payloadObject's setObject:buildNumber forKey:"build"
    set {encoded, encodeError} to current application's NSJSONSerialization's dataWithJSONObject:payloadObject options:0 |error|:(reference)
    if encoded is missing value then error "Invalid app metadata."
    return (current application's NSString's alloc()'s initWithData:encoded encoding:4) as text
end appMetadata

on verifyCodex(appPath, expectedBuild)
    my validateTarget(appPath)
    set metadata to current application's NSDictionary's dictionaryWithContentsOfFile:(appPath & "/Contents/Info.plist")
    if metadata is missing value then error "The app metadata cannot be read."
    if (metadata's objectForKey:"CFBundleIdentifier") as text is not "com.openai.codex" then error "This is not the official Codex app."
    set actualBuild to (metadata's objectForKey:"CFBundleVersion") as text
    if actualBuild is "" or (count of actualBuild) > 12 then error "Invalid installed Codex build."
    repeat with c in characters of actualBuild
        if "0123456789" does not contain (c as text) then error "Invalid installed Codex build."
    end repeat
    if expectedBuild is not "" and actualBuild is not expectedBuild then error "Codex’s build changed. Download it again."
    set requirement to "=anchor apple generic and identifier \"com.openai.codex\" and certificate leaf[subject.OU] = \"2DC432GLL2\""
    my runTool("/usr/bin/codesign", {"--verify", "--deep", "--strict", "--all-architectures", "-R", requirement, appPath})
    my runTool("/usr/sbin/spctl", {"--assess", "--type", "execute", appPath})
    return actualBuild
end verifyCodex

on verifyProviderApp(appPath, expectedVersion, provider)
    if provider is "codex" then return my verifyCodex(appPath, expectedVersion)
    return my verifyApp(appPath, expectedVersion)
end verifyProviderApp

on verifyApp(appPath, expectedVersion)
    set appURL to current application's NSURL's fileURLWithPath:appPath
    if (appURL's URLByResolvingSymlinksInPath()'s |path|() as text) is not (appURL's URLByStandardizingPath()'s |path|() as text) then error "The Claude app must not be a link."
    -- Read fresh metadata: NSBundle caches values across replacement at a path.
    set metadata to current application's NSDictionary's dictionaryWithContentsOfFile:(appPath & "/Contents/Info.plist")
    if metadata is missing value then error "The download does not contain the official Claude app."
    set identifier to (metadata's objectForKey:"CFBundleIdentifier") as text
    set actualVersion to (metadata's objectForKey:"CFBundleShortVersionString") as text
    if identifier is not "com.anthropic.claudefordesktop" then error "The download does not contain the official Claude app."
    if expectedVersion is not "" then
        if actualVersion is not expectedVersion then error "Claude’s downloaded version does not match. Download it again."
    end if
    set requirement to "=anchor apple generic and identifier \"com.anthropic.claudefordesktop\" and certificate leaf[subject.OU] = \"Q6L2SF6YDW\""
    my runTool("/usr/bin/codesign", {"--verify", "--deep", "--strict", "--all-architectures", "-R", requirement, appPath})
    my runTool("/usr/sbin/spctl", {"--assess", "--type", "execute", appPath})
    return actualVersion
end verifyApp

on installApp(source, target, expectedVersion, uniqueID)
    my installProviderApp(source, target, expectedVersion, uniqueID, "claude", my readOwner(target))
end installApp

on installProviderApp(source, target, expectedVersion, uniqueID, provider, profileOwner)
    my replaceProviderApp(source, target, expectedVersion, uniqueID, provider, profileOwner, {})
end installProviderApp

on replaceProviderApp(source, target, expectedVersion, uniqueID, provider, profileOwner, closeRequest)
    my validateInstallationTarget(target)
    if profileOwner is not "" then my validateOwner(profileOwner)
    if target starts with ("/Applications/pt-" & provider & "-") and profileOwner is "" then error "This profile app’s ownership could not be verified. Open the profile in PT Launcher first."
    set fm to current application's NSFileManager's defaultManager()
    set destination to ((current application's NSURL's fileURLWithPath:target)'s URLByDeletingLastPathComponent()'s |path|()) as text
    my makeFolder(destination)
    set stage to destination & "/.ClaudeLauncher-stage-" & uniqueID
    set backup to destination & "/.ClaudeLauncher-backup-" & uniqueID & ".app"
    set stagedApp to stage & "/Claude.app"
    set backedUp to false
    set placed to false
    set targetExistedAtStart to (fm's fileExistsAtPath:target) as boolean
    if targetExistedAtStart then
        if profileOwner is not "" then
            my adoptUntagged(target, profileOwner, provider)
            my requireOwner(target, profileOwner)
        end if
        -- The existing copy is being replaced: read its identity and version only.
        set previousVersion to my installationVersion(target, provider)
        set versionOrder to (current application's NSString's stringWithString:previousVersion)'s compare:expectedVersion options:(current application's NSNumericSearch)
        if (versionOrder as integer) is not -1 then return
    end if
    my makeFolder(stage)
    try
        -- APFS clones keep preparation fast; other filesystems use a normal copy.
        try
            my runTool("/bin/cp", {"-cR", source, stagedApp})
        on error
            fm's removeItemAtPath:stagedApp |error|:(missing value)
            set {ok, failure} to fm's copyItemAtPath:source toPath:stagedApp |error|:(reference)
            if not (ok as boolean) then error (failure's localizedDescription() as text)
        end try
        -- The staged copy always gets the full signature check; Gatekeeper's
        -- assessment runs once per vendor build every 12 hours.
        my verifyOnce(stagedApp, expectedVersion, provider)
        if profileOwner is not "" then my runTool("/usr/bin/xattr", {"-w", "com.picktek.pt-launcher.profile-owner", profileOwner, stagedApp})
        if (fm's fileExistsAtPath:target) as boolean then
            -- A fresh installation must not replace a file created while staging.
            if not targetExistedAtStart then error "Another app appeared at the destination. It has been left unchanged."
            if profileOwner is not "" then my requireOwner(target, profileOwner)
            if my installationVersion(target, provider) is not previousVersion then error "The app changed while preparing. Check for updates and choose Update again."
        end if
        my closeApprovedApp(closeRequest, provider, target, profileOwner)
        my requireClosed(provider, target)
        if targetExistedAtStart then
            -- Older vendor processes may apply their own queued update on quit.
            -- Do not overwrite a version that changed while we were closing it.
            if my installationVersion(target, provider) is not previousVersion then error "The app changed while closing. Check for updates and choose Update again."
        end if
        if (fm's fileExistsAtPath:target) as boolean then
            if not targetExistedAtStart then error "Another app appeared at the destination. It has been left unchanged."
            if profileOwner is not "" then my requireOwner(target, profileOwner)
            set {ok, failure} to fm's moveItemAtPath:target toPath:backup |error|:(reference)
            if not (ok as boolean) then error (failure's localizedDescription() as text)
            set backedUp to true
        end if
        set {ok, failure} to fm's moveItemAtPath:stagedApp toPath:target |error|:(reference)
        if not (ok as boolean) then error (failure's localizedDescription() as text)
        set placed to true
        -- A same-volume rename moves the verified copy without changing it.
        my confirmInstalled(target, expectedVersion, provider)
    on error reason number errorNumber
        if placed then fm's removeItemAtPath:target |error|:(missing value)
        if backedUp then
            set {restored, restoreError} to fm's moveItemAtPath:backup toPath:target |error|:(reference)
            if not (restored as boolean) then error "Your previous app is preserved at " & backup & ". Restore it to " & target & " before continuing."
        end if
        fm's removeItemAtPath:stage |error|:(missing value)
        error reason number errorNumber
    end try
    fm's removeItemAtPath:stage |error|:(missing value)
    -- Only our verified old app bundle is removed; profile data is elsewhere.
    if backedUp then fm's removeItemAtPath:backup |error|:(missing value)
end replaceProviderApp

-- Gatekeeper assessments are remembered by the vendor-sealed resource manifest,
-- outside the app sandbox, for 12 hours. A copy reuses one only after its own
-- complete signature check passes.
on verificationFolder()
    return (current application's NSHomeDirectory() as text) & "/Library/Caches/com.picktek.pt-launcher.desktop-install"
end verificationFolder

on verificationKey(appPath, expectedVersion, provider)
    if expectedVersion is "" or (count of expectedVersion) > 40 then error "Invalid app version."
    repeat with c in characters of expectedVersion
        if "0123456789." does not contain (c as text) then error "Invalid app version."
    end repeat
    set digest to my runTool("/usr/bin/shasum", {"-a", "256", appPath & "/Contents/_CodeSignature/CodeResources"})
    return provider & "-" & expectedVersion & "-" & (text 1 thru 64 of digest)
end verificationKey

on isVerified(verified)
    set attributes to current application's NSFileManager's defaultManager()'s attributesOfItemAtPath:(my verificationFolder() & "/" & verified) |error|:(missing value)
    if attributes is missing value then return false
    -- Recheck at least daily so a revoked vendor signature is noticed.
    return ((attributes's fileModificationDate()'s timeIntervalSinceNow()) as real) > -43200
end isVerified

on rememberVerified(verified)
    set fm to current application's NSFileManager's defaultManager()
    set cacheFolder to my verificationFolder()
    my makeFolder(cacheFolder)
    repeat with entry in ((fm's contentsOfDirectoryAtPath:cacheFolder |error|:(missing value)) as list)
        if not my isVerified(entry as text) then fm's removeItemAtPath:(cacheFolder & "/" & (entry as text)) |error|:(missing value)
    end repeat
    fm's createFileAtPath:(cacheFolder & "/" & verified) |contents|:(missing value) attributes:(missing value)
end rememberVerified

on verifyOnce(appPath, expectedVersion, provider)
    set verified to my verificationKey(appPath, expectedVersion, provider)
    if my isVerified(verified) then
        my verifyCopy(appPath, expectedVersion, provider)
        return
    end if
    my verifyProviderApp(appPath, expectedVersion, provider)
    if my verificationKey(appPath, expectedVersion, provider) is not verified then error "The app changed while it was being checked. Choose Update again."
    my rememberVerified(verified)
end verifyOnce

on installationVersion(appPath, provider)
    set metadata to current application's NSDictionary's dictionaryWithContentsOfFile:(appPath & "/Contents/Info.plist")
    if metadata is missing value then error "The installed app moved while closing. Choose Update again."
    set identifier to "com.anthropic.claudefordesktop"
    set versionKey to "CFBundleShortVersionString"
    if provider is "codex" then
        set identifier to "com.openai.codex"
        set versionKey to "CFBundleVersion"
    end if
    if (metadata's objectForKey:"CFBundleIdentifier") as text is not identifier then error "Another app is at this location. It has been left unchanged."
    return (metadata's objectForKey:versionKey) as text
end installationVersion

on confirmInstalled(appPath, expectedVersion, provider)
    if my installationVersion(appPath, provider) is not expectedVersion then error "The installed version could not be confirmed."
end confirmInstalled

-- Every copy gets the complete signature check, nested code included. Only the
-- Gatekeeper assessment of an already assessed vendor build is skipped.
on verifyCopy(appPath, expectedVersion, provider)
    my confirmInstalled(appPath, expectedVersion, provider)
    set requirement to "=anchor apple generic and identifier \"com.anthropic.claudefordesktop\" and certificate leaf[subject.OU] = \"Q6L2SF6YDW\""
    if provider is "codex" then set requirement to "=anchor apple generic and identifier \"com.openai.codex\" and certificate leaf[subject.OU] = \"2DC432GLL2\""
    my runTool("/usr/bin/codesign", {"--verify", "--deep", "--strict", "--all-architectures", "-R", requirement, appPath})
end verifyCopy

on closeApprovedApp(closeRequest, provider, target, profileOwner)
    if (count of closeRequest) is 0 then return
    if (count of closeRequest) is not 3 then error "Invalid update approval."
    set pid to (item 1 of closeRequest) as integer
    -- Launch time arrives in whole milliseconds; doubleValue ignores region formats.
    set expectedStart to ((current application's NSString's stringWithString:(item 2 of closeRequest))'s doubleValue() as real) / 1000
    set expectedPath to item 3 of closeRequest
    if pid < 1 or expectedStart < 1 then error "Invalid update approval."
    -- The approved process may run from a shared or older copy rather than the
    -- target. The PID, launch time, bundle ID and exact path below pin it.
    if expectedPath is not target then my validateTarget(expectedPath)
    set approvedApp to current application's NSRunningApplication's runningApplicationWithProcessIdentifier:pid
    if approvedApp is missing value then return
    if (approvedApp's isTerminated()) as boolean then return
    set identifier to "com.anthropic.claudefordesktop"
    if provider is "codex" then set identifier to "com.openai.codex"
    if (approvedApp's bundleIdentifier() as text) is not identifier then error "The approved profile process changed. Nothing was closed."
    if (approvedApp's bundleURL()'s URLByResolvingSymlinksInPath()'s |path|() as text) is not expectedPath then error "The approved profile app changed. Nothing was closed."
    set actualStart to (approvedApp's launchDate()'s timeIntervalSince1970()) as real
    if actualStart - expectedStart > 0.001 or expectedStart - actualStart > 0.001 then error "The approved profile process restarted. Choose Update again."
    if not (approvedApp's terminate()) as boolean then error "The profile could not close normally. Finish its work and choose Update again."
    -- The app may ask its user to confirm first. Say so after two seconds, and
    -- allow two minutes to answer; other profiles keep updating meanwhile.
    repeat with attempt from 1 to 1200
        if (approvedApp's isTerminated()) as boolean then return
        if (attempt as integer) is 20 then
            current application's NSDistributedNotificationCenter's defaultCenter()'s postNotificationName:"com.picktek.pt-launcher.waiting-to-close" object:target userInfo:(missing value) deliverImmediately:true
        end if
        delay 0.1
    end repeat
    error "The profile is still open. Finish any save dialog and choose Update again."
end closeApprovedApp

on requireClosed(provider, target)
    set targetPath to ((current application's NSURL's fileURLWithPath:target)'s URLByResolvingSymlinksInPath()'s |path|()) as text
    repeat with appPath in my runningAppPaths(provider)
        if (appPath as text) is targetPath then error "This app copy is still open. Close its profile before installing."
    end repeat
end requireClosed

on runningAppPaths(provider)
    set identifier to "com.anthropic.claudefordesktop"
    if provider is "codex" then set identifier to "com.openai.codex"
    set runningApps to current application's NSRunningApplication's runningApplicationsWithBundleIdentifier:identifier
    set paths to {}
    repeat with runningApp in runningApps
        if not (runningApp's isTerminated() as boolean) then
            set appURL to runningApp's bundleURL()
            if appURL is not missing value then
                set end of paths to appURL's URLByResolvingSymlinksInPath()'s |path|() as text
            end if
        end if
    end repeat
    return paths
end runningAppPaths

on runTool(executablePath, argumentsList)
    set processTask to current application's NSTask's alloc()'s init()
    processTask's setExecutableURL:(current application's NSURL's fileURLWithPath:executablePath)
    processTask's setArguments:argumentsList
    set outputPipe to current application's NSPipe's pipe()
    processTask's setStandardOutput:outputPipe
    processTask's setStandardError:outputPipe
    set {started, launchError} to processTask's launchAndReturnError:(reference)
    if not (started as boolean) then error (launchError's localizedDescription() as text)
    set outputData to outputPipe's fileHandleForReading()'s readDataToEndOfFile()
    processTask's waitUntilExit()
    set output to (current application's NSString's alloc()'s initWithData:outputData encoding:(current application's NSUTF8StringEncoding)) as text
    if (processTask's terminationStatus() as integer) is not 0 then error "The app could not be installed: " & output
    return output
end runTool
