#import <AppKit/AppKit.h>
#import <FlutterMacOS/FlutterMacOS.h>
#import <Metal/Metal.h>
#import <QuartzCore/CAMetalLayer.h>

static bool closed;
static int exitStatus = EXIT_FAILURE;

@interface SceneApplication : NSObject <NSApplicationDelegate, NSWindowDelegate>
@property(nonatomic, strong) NSWindow *window;
@property(nonatomic, strong) CAMetalLayer *metalLayer;
@end

@implementation SceneApplication {
  FlutterEngine *_engine;
}
- (void)applicationDidFinishLaunching:(NSNotification *)notification {
  _engine = [[FlutterEngine alloc] initWithName:@"Scene" project:nil];
  if (![_engine runWithEntrypoint:nil]) {
    NSLog(@"Could not start Flutter Zero");
    exit(EXIT_FAILURE);
  }
}
- (void)shutdown {
  [_engine shutDownEngine];
  _engine = nil;
}

- (void)windowWillClose:(NSNotification *)notification {
  closed = true;
}

- (NSApplicationTerminateReply)applicationShouldTerminate:(NSApplication *)app {
  // Let Dart finish its current frame and dispose the Scene before VM shutdown.
  closed = true;
  return NSTerminateCancel;
}

- (void)dealloc {
  _window.delegate = nil;
}
@end

// Flutter Zero runs the root isolate on the AppKit thread. The window owns
// the borrowed layer while Dart acquires and presents its drawables.
extern "C" void *SceneMetalOpenWindow(void *device, int width, int height,
                                      const char *title) {
  assert(NSThread.isMainThread);
  SceneApplication *host = (SceneApplication *)NSApp.delegate;
  if (closed || host.window)
    return nullptr;
  NSRect rect = NSMakeRect(0, 0, width * .75, height * .75);
  NSWindow *window = [[NSWindow alloc]
      initWithContentRect:rect
                styleMask:NSWindowStyleMaskTitled | NSWindowStyleMaskClosable |
                          NSWindowStyleMaskMiniaturizable |
                          NSWindowStyleMaskResizable
                  backing:NSBackingStoreBuffered
                    defer:NO];
  window.releasedWhenClosed = NO;
  window.delegate = host;
  window.title = [NSString stringWithUTF8String:title];
  window.contentAspectRatio = rect.size;
  CAMetalLayer *layer = [CAMetalLayer layer];
  layer.device = (__bridge id<MTLDevice>)device;
  layer.pixelFormat = MTLPixelFormatBGRA8Unorm;
  layer.framebufferOnly = YES;
  layer.displaySyncEnabled = YES;
  window.contentView.wantsLayer = YES;
  window.contentView.layer = layer;
  layer.drawableSize = CGSizeMake(width, height);
  host.window = window;
  host.metalLayer = layer;
  [window center];
  [window makeKeyAndOrderFront:nil];
  [NSApp activateIgnoringOtherApps:YES];
  return (__bridge void *)layer;
}

extern "C" bool SceneMetalClosed() { return closed; }

extern "C" void SceneMetalCloseWindow() {
  assert(NSThread.isMainThread);
  SceneApplication *host = (SceneApplication *)NSApp.delegate;
  if (host.window.visible)
    [host.window close];
  host.window.delegate = nil;
  host.window = nil;
  host.metalLayer = nil;
}

int main(int argc, char **argv) {
  @autoreleasepool {
    [NSApplication sharedApplication];
    [NSApp setActivationPolicy:NSApplicationActivationPolicyRegular];
    __attribute__((objc_precise_lifetime)) SceneApplication *host =
        [SceneApplication new];
    NSApp.delegate = host;
    NSMenu *bar = [NSMenu new];
    NSMenuItem *app = [NSMenuItem new];
    [bar addItem:app];
    app.submenu = [NSMenu new];
    [app.submenu addItemWithTitle:@"Quit Scene"
                           action:@selector(terminate:)
                    keyEquivalent:@"q"];
    NSApp.mainMenu = bar;

    [NSApp run];
    [host shutdown];
    NSApp.delegate = nil;
  }
  return exitStatus;
}

extern "C" void SceneMetalFinish(int code) {
  // Stop after the Dart entry point returns to the platform run loop.
  exitStatus = code;
  dispatch_async(dispatch_get_main_queue(), ^{
    [NSApp stop:nil];
    [NSApp postEvent:[NSEvent otherEventWithType:NSEventTypeApplicationDefined
                                        location:NSZeroPoint
                                   modifierFlags:0
                                       timestamp:0
                                    windowNumber:0
                                         context:nil
                                         subtype:0
                                           data1:0
                                           data2:0]
             atStart:YES];
  });
}
