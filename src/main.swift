// Single-binary variant of the trampoline's MainApp/main.mm: UnityFramework is linked statically into the
// executable instead of being a separate framework bundle.
import Foundation

let unity = UnityFramework.getInstance()!
unity.setExecuteHeader(#dsohandle.assumingMemoryBound(to: mach_header_64.self))
unity.runUIApplicationMain(withArgc: CommandLine.argc, argv: CommandLine.unsafeArgv)
