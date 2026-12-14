use framework "Foundation"
use framework "AppKit"
use scripting additions

-- Adapted from Claude Launcher's native-permission launch bridge.
-- Fixed operations only. No shell evaluation, passwords, download, or force quit.
on run inputs
    if (count of inputs) < 1 then error "Missing profile operation."
    set operation to item 1 of inputs
    if operation is "check" and (count of inputs) is 1 then return "codex-launcher-bridge-1"
    if operation is "status" then
        if (count of inputs) is not 2 then error "Invalid status request."
        set desktopPath to item 2 of inputs
        if desktopPath does not start with "/" then error "Invalid profile path."
        set runningApp to my existingProfile(desktopPath)
        if runningApp is missing value then return "closed"
        set started to current application's NSNumber's numberWithDouble:(runningApp's launchDate()'s timeIntervalSince1970())
        return ((runningApp's processIdentifier()) as text) & ":" & (started's stringValue() as text)
    end if
    if operation is "account" or operation is "usage" then
        if (count of inputs) is not 3 then error "Invalid account request."
        return my readAccount(item 2 of inputs, item 3 of inputs, operation is "usage")
    end if
    if operation is "launch" then
        if (count of inputs) is not 4 then error "Invalid launch request."
        set appPath to item 2 of inputs
        set desktopPath to item 3 of inputs
        set codexPath to item 4 of inputs
        if appPath does not start with "/" or desktopPath does not start with "/" or codexPath does not start with "/" then error "The profile folder is unavailable."
        if desktopPath is codexPath then error "Profile storage must use separate folders."
        set appURL to current application's NSURL's fileURLWithPath:appPath
        set appBundle to current application's NSBundle's bundleWithURL:appURL
        if appBundle is missing value then error "The Codex application is unavailable."
        if (appBundle's bundleIdentifier() as text) is not "com.openai.codex" then error "Select the official Codex desktop app."
        set alreadyOpen to my existingProfile(desktopPath)
        if alreadyOpen is not missing value then return (alreadyOpen's processIdentifier()) as integer
        set launchConfig to current application's NSMutableDictionary's dictionary()
        launchConfig's setObject:{"--user-data-dir=" & desktopPath} forKey:(current application's NSWorkspaceLaunchConfigurationArguments)
        set environment to current application's NSMutableDictionary's dictionary()
        environment's setObject:"false" forKey:"CODEX_SPARKLE_ENABLED"
        environment's setObject:codexPath forKey:"CODEX_HOME"
        environment's setObject:desktopPath forKey:"CODEX_ELECTRON_USER_DATA_PATH"
        launchConfig's setObject:environment forKey:(current application's NSWorkspaceLaunchConfigurationEnvironment)
        set {openedApp, launchError} to current application's NSWorkspace's sharedWorkspace()'s launchApplicationAtURL:appURL options:(current application's NSWorkspaceLaunchNewInstance) configuration:launchConfig |error|:(reference)
        if openedApp is missing value then error (launchError's localizedDescription() as text)
        return (openedApp's processIdentifier()) as integer
    end if
    if operation is "focus" or operation is "quit" then
        if (count of inputs) is not 4 then error "Invalid process request."
        set pid to (item 2 of inputs) as integer
        set expectedStart to (current application's NSString's stringWithString:(item 3 of inputs))'s doubleValue() as real
        set desktopPath to item 4 of inputs
        if pid < 1 or expectedStart < 1 or desktopPath does not start with "/" then error "Invalid process identity."
        set runningApp to current application's NSRunningApplication's runningApplicationWithProcessIdentifier:pid
        if runningApp is missing value then error "This Codex profile has closed."
        if (runningApp's bundleIdentifier() as text) is not "com.openai.codex" then error "This process is not Codex."
        set actualStart to (runningApp's launchDate()'s timeIntervalSince1970()) as real
        if actualStart - expectedStart > 0.001 or expectedStart - actualStart > 0.001 then error "This process no longer matches the profile."
        if not my matchesProfile(runningApp, desktopPath) then error "This process belongs to another profile."
        if operation is "focus" then
            if (runningApp's activateWithOptions:(current application's NSApplicationActivateAllWindows)) as boolean then return "focused"
            error "macOS did not confirm profile focus. Use its Dock icon."
        end if
        if not ((runningApp's terminate()) as boolean) then error "Codex declined to close. Respond to any dialog in that profile."
        -- The native caller waits asynchronously for the verified PID to exit.
        -- Blocking this script's run loop can leave NSRunningApplication stale.
        return "closing"
    end if
    error "Unknown profile operation."
end run

on matchesProfile(candidate, desktopPath)
    set processTask to current application's NSTask's alloc()'s init()
    processTask's setExecutableURL:(current application's NSURL's fileURLWithPath:"/bin/ps")
    processTask's setArguments:{"-p", ((candidate's processIdentifier()) as integer) as text, "-o", "command="}
    set outputPipe to current application's NSPipe's pipe()
    processTask's setStandardOutput:outputPipe
    processTask's setStandardError:(current application's NSFileHandle's fileHandleWithNullDevice())
    set {started, taskError} to processTask's launchAndReturnError:(reference)
    if not (started as boolean) then return false
    set outputData to outputPipe's fileHandleForReading()'s readDataToEndOfFile()
    processTask's waitUntilExit()
    set commandText to current application's NSString's alloc()'s initWithData:outputData encoding:(current application's NSUTF8StringEncoding)
    if commandText is missing value then return false
    set commandText to commandText's stringByTrimmingCharactersInSet:(current application's NSCharacterSet's whitespaceAndNewlineCharacterSet())
    return (commandText as text) ends with (" --user-data-dir=" & desktopPath)
end matchesProfile

on existingProfile(desktopPath)
    set matchedApp to missing value
    set candidates to current application's NSRunningApplication's runningApplicationsWithBundleIdentifier:"com.openai.codex"
    repeat with candidate in (candidates as list)
        if my matchesProfile(candidate, desktopPath) then
            if matchedApp is not missing value then return missing value
            set matchedApp to contents of candidate
        end if
    end repeat
    return matchedApp
end existingProfile

-- Read only account/read and account/rateLimits/read. The short-lived CLI has its
-- own pipes and a 20-second deadline. Tokens are never decoded or returned.
on readAccount(appPath, codexPath, includeUsage)
    if appPath does not start with "/" or codexPath does not start with "/" or codexPath does not end with "/codex" then error "Invalid account profile."
    set appURL to current application's NSURL's fileURLWithPath:appPath
    set appBundle to current application's NSBundle's bundleWithURL:appURL
    if appBundle is missing value then error "Codex is unavailable."
    if (appBundle's bundleIdentifier() as text) is not "com.openai.codex" then error "Select the official Codex app."
    set cliPath to appPath & "/Contents/Resources/codex-cli/CodexCLI.app/Contents/MacOS/codex"
    set fm to current application's NSFileManager's defaultManager()
    set profileURL to current application's NSURL's fileURLWithPath:codexPath
    set libraryURL to profileURL's URLByDeletingLastPathComponent()'s URLByDeletingLastPathComponent()
    set outputDirectory to libraryURL's URLByAppendingPathComponent:"_pt/codex/usage"
    set {created, folderError} to fm's createDirectoryAtURL:outputDirectory withIntermediateDirectories:true attributes:(missing value) |error|:(reference)
    if not (created as boolean) then error "The usage check folder is unavailable."
    set outputPath to (outputDirectory's |path|() as text) & "/check-" & (current application's NSUUID's UUID()'s UUIDString() as text)
    set permissions to current application's NSDictionary's dictionaryWithObject:384 forKey:(current application's NSFilePosixPermissions)
    if not ((fm's createFileAtPath:outputPath |contents|:(missing value) attributes:permissions) as boolean) then error "The account check could not start."
    set outputFile to current application's NSFileHandle's fileHandleForWritingAtPath:outputPath
    set inputPipe to current application's NSPipe's pipe()
    set processTask to current application's NSTask's alloc()'s init()
    processTask's setExecutableURL:(current application's NSURL's fileURLWithPath:cliPath)
    processTask's setCurrentDirectoryURL:(current application's NSURL's fileURLWithPath:codexPath)
    processTask's setArguments:{"app-server", "--listen", "stdio://"}
    set environment to current application's NSMutableDictionary's dictionary()
    environment's setObject:(current application's NSHomeDirectory()) forKey:"HOME"
    environment's setObject:codexPath forKey:"CODEX_HOME"
    environment's setObject:"/usr/bin:/bin:/usr/sbin:/sbin" forKey:"PATH"
    processTask's setEnvironment:environment
    processTask's setStandardInput:inputPipe
    processTask's setStandardOutput:outputFile
    processTask's setStandardError:(current application's NSFileHandle's fileHandleWithNullDevice())
    try
        set {started, taskError} to processTask's launchAndReturnError:(reference)
        if not (started as boolean) then error (taskError's localizedDescription() as text)
        my sendAccountLine(inputPipe, "{\"id\":1,\"method\":\"initialize\",\"params\":{\"clientInfo\":{\"name\":\"picktek_codex_launcher\",\"version\":\"1.0.0\"},\"capabilities\":{\"experimentalApi\":false}}}")
        set deadline to current application's NSDate's dateWithTimeIntervalSinceNow:20
        set expectedID to 1
        set originalAccount to missing value
        set usagePayload to current application's NSNull's |null|()
        set resultJSON to missing value
        repeat while (deadline's timeIntervalSinceNow() as real) > 0 and resultJSON is missing value
            set bytes to current application's NSData's dataWithContentsOfFile:outputPath
            if bytes is not missing value then
                if (bytes's |length|() as integer) > 1048576 then error "The account response was too large."
                set responseText to (current application's NSString's alloc()'s initWithData:bytes encoding:4) as text
                repeat with lineText in paragraphs of responseText
                    set lineString to current application's NSString's stringWithString:(lineText as text)
                    set lineData to lineString's dataUsingEncoding:4
                    set {response, parseError} to current application's NSJSONSerialization's JSONObjectWithData:lineData options:0 |error|:(reference)
                    if response is not missing value then
                        set responseMethod to response's objectForKey:"method"
                        if includeUsage and responseMethod is not missing value and originalAccount is not missing value then
                            if (responseMethod as text) is "account/updated" then
                                set notificationParams to response's objectForKey:"params"
                                set reportedMode to notificationParams's objectForKey:"authMode"
                                if not ((originalAccount's objectForKey:"type")'s isEqual:reportedMode) as boolean then error "The account changed during the usage check. Try again."
                            end if
                        end if
                        set responseID to response's objectForKey:"id"
                        if responseID is not missing value then
                          if (responseID as integer) is expectedID then
                            if (response's objectForKey:"error") is not missing value and expectedID is not 3 then error "Codex could not read this account."
                            if expectedID is 1 then
                                set expectedID to 2
                                my sendAccountLine(inputPipe, "{\"method\":\"initialized\"}")
                                my sendAccountLine(inputPipe, "{\"id\":2,\"method\":\"account/read\",\"params\":{\"refreshToken\":false}}")
                            else if expectedID is 2 then
                                set payload to response's objectForKey:"result"
                                if payload is missing value then error "Codex could not read this account."
                                set accountData to payload's objectForKey:"account"
                                set queryUsage to false
                                if includeUsage and accountData is not missing value and accountData is not (current application's NSNull's |null|()) then
                                    set queryUsage to ((accountData's objectForKey:"type") as text) is not "apikey"
                                end if
                                if queryUsage then
                                    set originalAccount to accountData
                                    set expectedID to 3
                                    my sendAccountLine(inputPipe, "{\"id\":3,\"method\":\"account/rateLimits/read\"}")
                                else
                                    set resultJSON to my encodeAccountResult(payload)
                                end if
                            else if expectedID is 3 then
                                set receivedUsage to response's objectForKey:"result"
                                if receivedUsage is not missing value then set usagePayload to receivedUsage
                                set expectedID to 4
                                my sendAccountLine(inputPipe, "{\"id\":4,\"method\":\"account/read\",\"params\":{\"refreshToken\":false}}")
                            else if expectedID is 4 then
                                set finalResult to response's objectForKey:"result"
                                if finalResult is missing value then error "The account changed during the usage check. Try again."
                                set finalAccount to finalResult's objectForKey:"account"
                                if not ((originalAccount's isEqual:finalAccount) as boolean) then error "The account changed during the usage check. Try again."
                                set combined to current application's NSMutableDictionary's dictionary()
                                combined's setObject:originalAccount forKey:"account"
                                combined's setObject:usagePayload forKey:"usage"
                                set resultJSON to my encodeAccountResult(combined)
                            end if
                          end if
                        end if
                    end if
                end repeat
            end if
            if resultJSON is missing value then current application's NSThread's sleepForTimeInterval:0.05
        end repeat
        if resultJSON is missing value then error "Codex did not answer the account check."
        inputPipe's fileHandleForWriting()'s closeFile()
        if (processTask's isRunning()) as boolean then processTask's terminate()
        outputFile's closeFile()
        fm's removeItemAtPath:outputPath |error|:(missing value)
        return resultJSON
    on error reason number errorNumber
        inputPipe's fileHandleForWriting()'s closeFile()
        if (processTask's isRunning()) as boolean then processTask's terminate()
        outputFile's closeFile()
        fm's removeItemAtPath:outputPath |error|:(missing value)
        error reason number errorNumber
    end try
end readAccount

on encodeAccountResult(payload)
    set {encoded, encodeError} to current application's NSJSONSerialization's dataWithJSONObject:payload options:0 |error|:(reference)
    if encoded is missing value then error "Codex returned an invalid account response."
    return (current application's NSString's alloc()'s initWithData:encoded encoding:4) as text
end encodeAccountResult

on sendAccountLine(inputPipe, lineText)
    set lineString to current application's NSString's stringWithString:(lineText & linefeed)
    inputPipe's fileHandleForWriting()'s writeData:(lineString's dataUsingEncoding:4)
end sendAccountLine
