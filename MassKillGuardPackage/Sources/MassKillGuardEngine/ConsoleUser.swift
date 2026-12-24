import Darwin

/// Who sits at the screen. Others can be logged in too, but see nothing.
enum ConsoleUser {
    /// `nil` at the login window.
    static var identifier: uid_t? {
        var status = stat()
        guard stat("/dev/console", &status) == 0, status.st_uid != 0 else {
            return nil
        }
        return status.st_uid
    }
}
