// url-router: a background (LSUIElement) app that LaunchServices hands URLs and files to.
// Each URL (a file arrives as its path) is passed as ONE argv entry to the dispatcher named
// by Info.plist's URLRouterDispatcher, via posix_spawn: no shell ever parses it. The
// dispatcher validates and routes; this binary only ferries the string. It quits 3 s after
// the last open. Default-handler claims are not made here (duti, modules/home/url-router.nix).
// `--check` is read-only: it prints every declared scheme/type this bundle does NOT own
// and exits 1 if there is any (duti exits 0 even when a UTI claim does not take).
#import <AppKit/AppKit.h>
#import <CoreServices/CoreServices.h>
#include <spawn.h>
#include <sys/wait.h>

extern char **environ;

static int check(void) {
  NSDictionary *info = NSBundle.mainBundle.infoDictionary;
  NSString *me = NSBundle.mainBundle.bundleIdentifier;
  int missing = 0;
  for (NSDictionary *t in info[@"CFBundleURLTypes"])
    for (NSString *s in t[@"CFBundleURLSchemes"]) {
      NSString *cur = CFBridgingRelease(LSCopyDefaultHandlerForURLScheme((__bridge CFStringRef)s));
      if ([cur caseInsensitiveCompare:me] != NSOrderedSame) {
        printf("scheme %s -> %s\n", s.UTF8String, cur ? cur.UTF8String : "-");
        missing++;
      }
    }
  for (NSDictionary *t in info[@"CFBundleDocumentTypes"])
    for (NSString *u in t[@"LSItemContentTypes"]) {
      NSString *cur = CFBridgingRelease(LSCopyDefaultRoleHandlerForContentType((__bridge CFStringRef)u, kLSRolesAll));
      if ([cur caseInsensitiveCompare:me] != NSOrderedSame) {
        printf("type %s -> %s\n", u.UTF8String, cur ? cur.UTF8String : "-");
        missing++;
      }
    }
  return missing ? 1 : 0;
}

@interface Router : NSObject <NSApplicationDelegate>
@end

@implementation Router
- (void)dispatch:(NSString *)arg {
  NSString *d = NSBundle.mainBundle.infoDictionary[@"URLRouterDispatcher"];
  if (!d || !arg) return;
  char *argv[] = {(char *)d.fileSystemRepresentation, (char *)arg.UTF8String, NULL};
  pid_t pid;
  if (posix_spawn(&pid, argv[0], NULL, NULL, argv, environ) == 0) {
    int status;
    waitpid(pid, &status, 0);
  }
}
- (void)application:(NSApplication *)app openURLs:(NSArray<NSURL *> *)urls {
  for (NSURL *u in urls) [self dispatch:(u.isFileURL ? u.path : u.absoluteString)];
  [self idleQuit];
}
- (void)idleQuit {
  [NSObject cancelPreviousPerformRequestsWithTarget:NSApp selector:@selector(terminate:) object:nil];
  [NSApp performSelector:@selector(terminate:) withObject:nil afterDelay:3.0];
}
- (void)applicationDidFinishLaunching:(NSNotification *)n {
  [self idleQuit];
}
@end

int main(int argc, const char *argv[]) {
  @autoreleasepool {
    if (argc > 1 && strcmp(argv[1], "--check") == 0) return check();
    NSApplication *app = NSApplication.sharedApplication;
    Router *r = [Router new];
    app.delegate = r;
    [app run];
  }
  return 0;
}
