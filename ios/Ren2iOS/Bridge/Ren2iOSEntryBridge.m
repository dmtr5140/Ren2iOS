#import "Ren2iOSEntryBridge.h"
#import "Ren2iOS-Swift.h"
#import <stdlib.h>

int ren2ios_entry_main(int argc, char **argv) {
    @autoreleasepool {
        [Ren2iOSLauncher presentLauncherAndWait];
    }

    int rc = launcher_main(argc, argv);
    exit(0);
    return rc;
}
