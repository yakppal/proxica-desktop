// Zero-patch entry point for Proxica code.
//
// +load runs when the class is registered at launch, before the app
// finishes launching. We only register an observer here and hand off to
// Swift (ProxicaBootstrap.run) once AppKit has finished launching, so no
// upstream Ghostty file needs an edit to call into Proxica.

#import <AppKit/AppKit.h>

@interface ProxicaLoader : NSObject
@end

@implementation ProxicaLoader

+ (void)load {
    [[NSNotificationCenter defaultCenter]
        addObserverForName:NSApplicationDidFinishLaunchingNotification
                    object:nil
                     queue:[NSOperationQueue mainQueue]
                usingBlock:^(NSNotification *note) {
        Class bootstrap = NSClassFromString(@"ProxicaBootstrap");
        SEL run = NSSelectorFromString(@"run");
        if (bootstrap != nil && [bootstrap respondsToSelector:run]) {
            void (*call)(id, SEL) = (void (*)(id, SEL))[bootstrap methodForSelector:run];
            call(bootstrap, run);
        } else {
            NSLog(@"[Proxica] ProxicaBootstrap.run not found; Proxica features disabled");
        }
    }];
}

@end
