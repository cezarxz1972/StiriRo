// Loaded into the app only by scripts/mac-check/scroll.sh (DYLD_INSERT_LIBRARIES), never shipped.
// Writes to $SCROLL_PROBE, one line per event, with wall-clock seconds:
//   F <time> <interval ms>        a display refresh the main thread answered
//   B <time> <busy ms>            the main thread worked this long without a pause (over 8 ms)
//   C <time> <cpu seconds> <MB>   total processor time and memory so far, once a second
#import <AppKit/AppKit.h>
#import <QuartzCore/QuartzCore.h>
#import <mach/mach.h>
#import <sys/resource.h>
#import <sys/time.h>

static FILE *out;
static double wall(void) { struct timeval t; gettimeofday(&t, NULL); return t.tv_sec + t.tv_usec / 1e6; }

@interface ScrollProbe : NSObject
@property double last, lastUsage;
@property(strong) CADisplayLink *link;
@end

@implementation ScrollProbe
- (void)tick:(CADisplayLink *)link {
    double now = wall();
    if (self.last > 0) fprintf(out, "F %.4f %.2f\n", now, (now - self.last) * 1000);
    self.last = now;
    if (now - self.lastUsage < 1) return;
    self.lastUsage = now;
    struct rusage usage;
    getrusage(RUSAGE_SELF, &usage);
    task_vm_info_data_t info;
    mach_msg_type_number_t count = TASK_VM_INFO_COUNT;
    task_info(mach_task_self(), TASK_VM_INFO, (task_info_t)&info, &count);
    double cpu = usage.ru_utime.tv_sec + usage.ru_stime.tv_sec + (usage.ru_utime.tv_usec + usage.ru_stime.tv_usec) / 1e6;
    fprintf(out, "C %.4f %.3f %.1f\n", now, cpu, info.phys_footprint / 1048576.0);
    fflush(out);
}
@end

static ScrollProbe *probe;

__attribute__((constructor)) static void start(void) {
    const char *path = getenv("SCROLL_PROBE");
    if (!path || !(out = fopen(path, "w"))) return;
    unsetenv("DYLD_INSERT_LIBRARIES");
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 5 * NSEC_PER_SEC), dispatch_get_main_queue(), ^{
        probe = [ScrollProbe new];
        probe.link = [NSScreen.mainScreen displayLinkWithTarget:probe selector:@selector(tick:)];
        [probe.link addToRunLoop:NSRunLoop.mainRunLoop forMode:NSRunLoopCommonModes];
        __block double woke = wall();
        CFRunLoopObserverRef observer = CFRunLoopObserverCreateWithHandler(NULL, kCFRunLoopAfterWaiting | kCFRunLoopBeforeWaiting, true, LONG_MAX,
            ^(CFRunLoopObserverRef o, CFRunLoopActivity activity) {
                double now = wall();
                if (activity == kCFRunLoopAfterWaiting) { woke = now; return; }
                if ((now - woke) > 0.008) fprintf(out, "B %.4f %.2f\n", now, (now - woke) * 1000);
            });
        CFRunLoopAddObserver(CFRunLoopGetMain(), observer, kCFRunLoopCommonModes);
    });
}
