#if DEBUG
    import SwiftUI
    import WealthCore

    /// DEBUG only, for simulator checks without driving the file picker (the simulator has no scriptable Files).
    /// Launch arguments: `-p12Path <file>` picks that file (read like the picker's, through `SetupModel.select`);
    /// `-autoImport` also runs the import. The password comes from the environment variable `WEALTH_P12_PASSWORD`
    /// (pass it with `SIMCTL_CHILD_WEALTH_P12_PASSWORD` to `simctl launch`: never on the command line, never logged) and
    /// is put in the password field, so the real Import path runs. Not compiled in Release.
    enum DebugImport {
        @MainActor private static var done = false

        @MainActor
        static func runIfRequested(model: SetupModel, password: Binding<String>) async {
            let args = ProcessInfo.processInfo.arguments
            guard !done, let index = args.firstIndex(of: "-p12Path"), index + 1 < args.count else { return }
            done = true
            let url = URL(fileURLWithPath: args[index + 1])
            guard let data = try? Data(contentsOf: url) else {
                model.fileUnreadable()
                return
            }
            model.select(fileName: url.lastPathComponent, data: data)
            password.wrappedValue = ProcessInfo.processInfo.environment["WEALTH_P12_PASSWORD"] ?? ""
            if args.contains("-autoImport") {
                let attempt = password.wrappedValue
                password.wrappedValue = ""
                model.importSelected(password: attempt)
            }
        }
    }
#endif
