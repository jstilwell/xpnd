#import "XPRDPResizeCoalescer.h"

@implementation XPRDPResizeCoalescer {
    NSTimeInterval _idle;
    void (^_handler)(CGSize);
    NSUInteger _generation;
    CGSize _size;
}

- (instancetype)initWithIdleInterval:(NSTimeInterval)seconds handler:(void (^)(CGSize))handler {
    if ((self = [super init])) {
        _idle = seconds;
        _handler = [handler copy];
    }
    return self;
}

- (void)noteSize:(CGSize)size {
    const NSUInteger generation = ++_generation;
    _size = size;
    __weak XPRDPResizeCoalescer *weakSelf = self;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(_idle * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        XPRDPResizeCoalescer *s = weakSelf;
        if (!s || s->_generation != generation)
            return;  // gone, or a newer size restarted the wait
        s->_handler(s->_size);
    });
}

@end
