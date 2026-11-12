#import <UnityFramework/UnityFramework.h>
#include <mach-o/ldsyms.h>

// Single-binary variant of the trampoline's MainApp/main.mm: UnityFramework is linked
// statically into the executable instead of being a separate framework bundle.
int main(int argc, char* argv[])
{
    @autoreleasepool
    {
        UnityFramework* ufw = [UnityFramework getInstance];
        [ufw setExecuteHeader: &_mh_execute_header];
        [ufw runUIApplicationMainWithArgc: argc argv: argv];
        return 0;
    }
}
