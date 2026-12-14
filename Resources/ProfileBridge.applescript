use framework "Foundation"
use framework "AppKit"
use scripting additions

-- Installed only after the user approves the macOS folder-access panel.
-- Fixed operations: health check, launch/focus a chosen Claude profile, normal quit.
-- No password access, arbitrary shell evaluation, network access, or force quit.
on run inputs
    set operation to item 1 of inputs
    if operation is "check" then return "claude-launcher-bridge-1"
    if operation is "status" then
        if (count of inputs) is not 2 then error "Invalid status request."
        set desktopPath to item 2 of inputs
        if desktopPath does not start with "/" then error "Invalid profile path."
        set runningApp to my existingProfile(desktopPath)
        if runningApp is missing value then return "closed"
        set started to current application's NSNumber's numberWithDouble:(runningApp's launchDate()'s timeIntervalSince1970())
        return ((runningApp's processIdentifier()) as text) & ":" & (started's stringValue() as text)
    end if
    if operation is "focus" then
        if (count of inputs) is not 3 then error "Invalid focus request."
        set pid to (item 2 of inputs) as integer
        set expectedStart to ((current application's NSString's stringWithString:(item 3 of inputs))'s doubleValue() as real) / 1000
        if pid < 1 or expectedStart < 1 then error "Invalid focus request."
        set runningApp to current application's NSRunningApplication's runningApplicationWithProcessIdentifier:pid
        if runningApp is missing value then error "This Claude profile has closed."
        if (runningApp's bundleIdentifier() as text) is not "com.anthropic.claudefordesktop" then error "This process is not Claude."
        set actualStart to (runningApp's launchDate()'s timeIntervalSince1970()) as real
        if actualStart - expectedStart > 1 or expectedStart - actualStart > 1 then error "This Claude profile has closed."
        if (runningApp's activateWithOptions:(current application's NSApplicationActivateAllWindows)) as boolean then return "focused"
        error "Claude could not bring this profile forward. Try its Dock icon."
    end if
    if operation is "launch" then
        if (count of inputs) is not 4 then error "Invalid launch request."
        set appPath to item 2 of inputs
        set desktopPath to item 3 of inputs
        set codePath to item 4 of inputs
        if desktopPath does not start with "/" or codePath does not start with "/" then error "The profile folder is unavailable."
        set appURL to current application's NSURL's fileURLWithPath:appPath
        set appBundle to current application's NSBundle's bundleWithURL:appURL
        if (appBundle's bundleIdentifier() as text) is not "com.anthropic.claudefordesktop" then error "Select the official Claude desktop app."
        set alreadyOpen to my existingProfile(desktopPath)
        if alreadyOpen is not missing value then
            alreadyOpen's activateWithOptions:(current application's NSApplicationActivateAllWindows)
            return (alreadyOpen's processIdentifier()) as integer
        end if
        set launchConfig to current application's NSMutableDictionary's dictionary()
        launchConfig's setObject:{"--user-data-dir=" & desktopPath} forKey:(current application's NSWorkspaceLaunchConfigurationArguments)
        set environment to current application's NSDictionary's dictionaryWithObject:codePath forKey:"CLAUDE_CONFIG_DIR"
        launchConfig's setObject:environment forKey:(current application's NSWorkspaceLaunchConfigurationEnvironment)
        set {openedApp, launchError} to current application's NSWorkspace's sharedWorkspace()'s launchApplicationAtURL:appURL options:(current application's NSWorkspaceLaunchNewInstance) configuration:launchConfig |error|:(reference)
        if openedApp is missing value then error (launchError's localizedDescription() as text)
        return (openedApp's processIdentifier()) as integer
    end if
    if operation is "quit" then
        if (count of inputs) is not 2 then error "Invalid close request."
        set pid to (item 2 of inputs) as integer
        set runningApp to current application's NSRunningApplication's runningApplicationWithProcessIdentifier:pid
        if runningApp is missing value then return "closed"
        if (runningApp's bundleIdentifier() as text) is not "com.anthropic.claudefordesktop" then error "This process is not Claude."
        runningApp's terminate()
        repeat 300 times
            if (runningApp's isTerminated()) as boolean then return "closed"
            delay 0.1
        end repeat
        error "Claude has not finished closing. Respond to any open Claude dialog, then try again."
    end if
    error "Unknown launch helper operation."
end run

-- Recover a profile that is already open, including after the launcher restarts.
-- ps receives a fixed argument array and only the PID of an identified Claude
-- application. No shell, environment dump, or user-derived command is executed.
on existingProfile(desktopPath)
    set matchedApp to missing value
    set candidates to current application's NSRunningApplication's runningApplicationsWithBundleIdentifier:"com.anthropic.claudefordesktop"
    repeat with candidate in (candidates as list)
        set processTask to current application's NSTask's alloc()'s init()
        processTask's setExecutableURL:(current application's NSURL's fileURLWithPath:"/bin/ps")
        processTask's setArguments:{"-p", ((candidate's processIdentifier()) as integer) as text, "-o", "command="}
        set outputPipe to current application's NSPipe's pipe()
        processTask's setStandardOutput:outputPipe
        processTask's setStandardError:(current application's NSFileHandle's fileHandleWithNullDevice())
        set {started, taskError} to processTask's launchAndReturnError:(reference)
        if started as boolean then
            set outputData to outputPipe's fileHandleForReading()'s readDataToEndOfFile()
            processTask's waitUntilExit()
            set commandText to current application's NSString's alloc()'s initWithData:outputData encoding:(current application's NSUTF8StringEncoding)
            if commandText is not missing value then
                set commandText to commandText's stringByTrimmingCharactersInSet:(current application's NSCharacterSet's whitespaceAndNewlineCharacterSet())
                if (commandText as text) ends with (" --user-data-dir=" & desktopPath) then
                    if matchedApp is not missing value then return missing value
                    set matchedApp to contents of candidate
                end if
            end if
        end if
    end repeat
    return matchedApp
end existingProfile
