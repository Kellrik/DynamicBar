on run argv
    set operation to item 1 of argv
    if operation is "open" then
        tell application "/Applications/Spotify.app" to activate
        return "opened"
    end if
    if application "/Applications/Spotify.app" is not running then return "closed"
    with timeout of 6 seconds
        tell application "/Applications/Spotify.app"
            if operation is "previous" then
                previous track
            else if operation is "next" then
                next track
            else if operation is "toggle" then
                playpause
            else if operation is "shuffle" then
                if shuffling enabled then set shuffling to not shuffling
            else if operation is "repeat" then
                if repeating enabled then set repeating to not repeating
            else if operation is "volume-step" then
                set newVolume to (sound volume) + (item 2 of argv as integer)
                if newVolume < 0 then set newVolume to 0
                if newVolume > 100 then set newVolume to 100
                set sound volume to newVolume
            else if operation is "volume" then
                set newVolume to item 2 of argv as integer
                if newVolume ≥ 0 and newVolume ≤ 100 then set sound volume to newVolume
            else if operation is "seek" then
                set player position to item 2 of argv as integer
            end if
            set playback to player state as text
            set volumeValue to sound volume
            set shuffleValue to shuffling as text
            set repeatValue to repeating as text
            if playback is "stopped" then return my joinFacts({playback, volumeValue, shuffleValue, repeatValue})
            set song to current track
            return my joinFacts({playback, volumeValue, shuffleValue, repeatValue, player position as text, duration of song as text, my clean(name of song), my clean(artist of song), artwork url of song})
        end tell
    end timeout
end run

on joinFacts(values)
    set AppleScript's text item delimiters to character id 31
    return values as text
end joinFacts

on clean(value)
    set AppleScript's text item delimiters to character id 31
    set chunks to text items of (value as text)
    set AppleScript's text item delimiters to " "
    return chunks as text
end clean
