use framework "Foundation"
use scripting additions

-- Legacy fixed CLI operations; authentication stays inside Claude’s signed CLI.
-- Desktop usage is launched directly by PT with sandbox inheritance.
on run inputs
    if (count of inputs) is 1 and (item 1 of inputs) is "check" then return "claude-launcher-bridge-1"
    if (count of inputs) is not 3 then error "Invalid Claude usage request."
    set operation to item 1 of inputs
    if operation is not "usage" and operation is not "login" then error "Unknown Claude usage operation."
    set codePath to item 2 of inputs
    set expectedEmail to item 3 of inputs
    if codePath does not start with "/" or codePath does not end with "/code" then error "Invalid Claude profile folder."
    if expectedEmail is "" or expectedEmail contains linefeed or expectedEmail contains return then error "The profile account is unavailable."
    set codePath to ((current application's NSURL's fileURLWithPath:codePath)'s URLByResolvingSymlinksInPath()'s |path|()) as text
    set cliPath to my officialCLI(codePath)
    return my performNative(operation, cliPath, codePath, expectedEmail)
end run

on officialCLI(codePath)
    set fm to current application's NSFileManager's defaultManager()
    set candidates to {(current application's NSHomeDirectory() as text) & "/.local/bin/claude", "/opt/homebrew/bin/claude", "/usr/local/bin/claude"}
    set profilePath to (current application's NSString's stringWithString:codePath)'s stringByDeletingLastPathComponent()
    set runtime to (profilePath as text) & "/desktop/claude-code"
    set enumerator to fm's enumeratorAtPath:runtime
    if enumerator is not missing value then
        repeat with relativePath in (enumerator's allObjects() as list)
            if (relativePath as text) ends with "/claude.app/Contents/MacOS/claude" then set end of candidates to runtime & "/" & (relativePath as text)
        end repeat
    end if
    repeat with candidate in candidates
        if (fm's isExecutableFileAtPath:candidate) as boolean then
            set verify to current application's NSTask's alloc()'s init()
            verify's setExecutableURL:(current application's NSURL's fileURLWithPath:"/usr/bin/codesign")
            verify's setArguments:{"--verify", "--strict", "-R", "=anchor apple generic and identifier \"com.anthropic.claude-code\" and certificate leaf[subject.OU] = \"Q6L2SF6YDW\"", candidate as text}
            verify's setStandardOutput:(current application's NSFileHandle's fileHandleWithNullDevice())
            verify's setStandardError:(current application's NSFileHandle's fileHandleWithNullDevice())
            set {started, ignored} to verify's launchAndReturnError:(reference)
            if started as boolean then
                set deadline to current application's NSDate's dateWithTimeIntervalSinceNow:5
                repeat while (verify's isRunning()) as boolean
                    if (deadline's timeIntervalSinceNow() as real) < 0 then exit repeat
                    delay 0.05
                end repeat
                if (verify's isRunning()) as boolean then
                    verify's terminate()
                else if (verify's terminationStatus() as integer) is 0 then
                    return ((current application's NSURL's fileURLWithPath:candidate)'s URLByResolvingSymlinksInPath()'s |path|()) as text
                end if
            end if
        end if
    end repeat
    error "Install or update the official Claude Code CLI to check usage."
end officialCLI

on performNative(operation, cliPath, codePath, expectedEmail)
    set fm to current application's NSFileManager's defaultManager()
    set codeURL to current application's NSURL's fileURLWithPath:codePath
    set library to codeURL's URLByDeletingLastPathComponent()'s URLByDeletingLastPathComponent()
    set work to library's URLByAppendingPathComponent:"_pt/claude/usage"
    set {created, ignored} to fm's createDirectoryAtURL:work withIntermediateDirectories:true attributes:(missing value) |error|:(reference)
    if not (created as boolean) then error "The usage check folder is unavailable."
    set outputPath to (work's |path|() as text) & "/check-" & (current application's NSUUID's UUID()'s UUIDString() as text)
    set permissions to current application's NSDictionary's dictionaryWithObject:384 forKey:(current application's NSFilePosixPermissions)
    if not ((fm's createFileAtPath:outputPath |contents|:(missing value) attributes:permissions) as boolean) then error "The usage check could not start."
    set outputFile to current application's NSFileHandle's fileHandleForWritingAtPath:outputPath
    set inputPipe to current application's NSPipe's pipe()
    set task to current application's NSTask's alloc()'s init()
    task's setExecutableURL:(current application's NSURL's fileURLWithPath:cliPath)
    task's setCurrentDirectoryURL:work
    set environment to current application's NSMutableDictionary's dictionary()
    environment's setObject:(current application's NSHomeDirectory()) forKey:"HOME"
    environment's setObject:"/usr/bin:/bin:/usr/sbin:/sbin" forKey:"PATH"
    environment's setObject:"en_US.UTF-8" forKey:"LANG"
    environment's setObject:codePath forKey:"CLAUDE_CONFIG_DIR"
    environment's setObject:"1" forKey:"DISABLE_AUTOUPDATER"
    environment's setObject:"1" forKey:"CLAUDE_CODE_DISABLE_NONESSENTIAL_TRAFFIC"
    task's setEnvironment:environment
    task's setStandardInput:inputPipe
    task's setStandardOutput:outputFile
    task's setStandardError:(current application's NSFileHandle's fileHandleWithNullDevice())
    if operation is "login" then
        task's setStandardOutput:(current application's NSFileHandle's fileHandleWithNullDevice())
        task's setArguments:{"--safe-mode", "auth", "login", "--claudeai", "--email", expectedEmail}
    else
        task's setArguments:{"--safe-mode", "--print", "--input-format", "stream-json", "--output-format", "stream-json", "--verbose", "--no-session-persistence", "--tools", "", "--strict-mcp-config", "--mcp-config", "{\"mcpServers\":{}}"}
    end if
    try
        set {started, ignored} to task's launchAndReturnError:(reference)
        if not (started as boolean) then error "Claude Code could not start."
        if operation is "login" then
            set deadline to current application's NSDate's dateWithTimeIntervalSinceNow:180
            repeat while (task's isRunning()) as boolean
                if (deadline's timeIntervalSinceNow() as real) < 0 then error "Claude Code sign-in timed out. Try again when ready."
                delay 0.2
            end repeat
            if (task's terminationStatus() as integer) is not 0 then error "Claude Code sign-in wasn’t completed."
            set answer to "{\"loginCompleted\":true}"
        else
            set deadline to current application's NSDate's dateWithTimeIntervalSinceNow:25
            my sendLine(inputPipe, "{\"type\":\"control_request\",\"request_id\":\"init\",\"request\":{\"subtype\":\"initialize\"}}")
            set expectedID to "init"
            set answer to missing value
            set lineOffset to 0
            repeat while (deadline's timeIntervalSinceNow() as real) > 0 and answer is missing value
                set bytes to current application's NSData's dataWithContentsOfFile:outputPath
                if bytes is not missing value then
                    if (bytes's |length|() as integer) > 1048576 then error "Claude Code returned too much data."
                    set content to current application's NSString's alloc()'s initWithData:bytes encoding:4
                    if content is not missing value then
                        set outputLines to (content's componentsSeparatedByString:linefeed) as list
                        if (count of outputLines) > 1 then
                            repeat with i from (lineOffset + 1) to ((count of outputLines) - 1)
                                set lineData to (current application's NSString's stringWithString:(item i of outputLines))'s dataUsingEncoding:4
                                set {jsonEvent, ignored} to current application's NSJSONSerialization's JSONObjectWithData:lineData options:0 |error|:(reference)
                                if jsonEvent is not missing value then
                                    if ((jsonEvent's objectForKey:"type") as text) is "control_response" then
                                        set response to jsonEvent's objectForKey:"response"
                                        if ((response's objectForKey:"request_id") as text) is expectedID then
                                            if ((response's objectForKey:"subtype") as text) is not "success" then error "Update Claude Code to use its native usage interface."
                                            set payload to response's objectForKey:"response"
                                            if expectedID is "init" then
                                                set account to payload's objectForKey:"account"
                                                set email to account's objectForKey:"email"
                                                if email is missing value then
                                                    set answer to "{\"signedIn\":false}"
                                                else if (email's lowercaseString() as text) is not ((current application's NSString's stringWithString:expectedEmail)'s lowercaseString() as text) then
                                                    set answer to "{\"accountMismatch\":true}"
                                                else
                                                    set expectedID to "usage"
                                                    my sendLine(inputPipe, "{\"type\":\"control_request\",\"request_id\":\"usage\",\"request\":{\"subtype\":\"get_usage\",\"skip_behaviors\":true}}")
                                                end if
                                            else
                                                set {encoded, ignored} to current application's NSJSONSerialization's dataWithJSONObject:payload options:0 |error|:(reference)
                                                if encoded is missing value then error "Claude Code returned an invalid usage response."
                                                set answer to (current application's NSString's alloc()'s initWithData:encoded encoding:4) as text
                                            end if
                                        end if
                                    end if
                                end if
                            end repeat
                            set lineOffset to (count of outputLines) - 1
                        end if
                    end if
                end if
                if not (task's isRunning() as boolean) and answer is missing value then error "Claude Code stopped before reporting usage."
                if answer is missing value then delay 0.05
            end repeat
            if answer is missing value then error "Claude Code usage check timed out."
        end if
        inputPipe's fileHandleForWriting()'s closeFile()
        if (task's isRunning()) as boolean then task's terminate()
        outputFile's closeFile()
        fm's removeItemAtPath:outputPath |error|:(missing value)
        return answer
    on error messageText number errorNumber
        try
            inputPipe's fileHandleForWriting()'s closeFile()
            if (task's isRunning()) as boolean then task's terminate()
            outputFile's closeFile()
            fm's removeItemAtPath:outputPath |error|:(missing value)
        end try
        error messageText number errorNumber
    end try
end performNative

on sendLine(inputPipe, lineText)
    inputPipe's fileHandleForWriting()'s writeData:((current application's NSString's stringWithString:(lineText & linefeed))'s dataUsingEncoding:4)
end sendLine
