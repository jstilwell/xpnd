#import "XPRDPFitRect.h"

CGRect XPRDPFitRect(CGSize desktop, CGRect bounds) {
    if (desktop.width <= 0 || desktop.height <= 0 || bounds.size.width <= 0 || bounds.size.height <= 0)
        return bounds;
    const CGFloat scale = MIN(bounds.size.width / desktop.width, bounds.size.height / desktop.height);
    const CGSize size = CGSizeMake(desktop.width * scale, desktop.height * scale);
    return CGRectMake(bounds.origin.x + (bounds.size.width - size.width) / 2,
                      bounds.origin.y + (bounds.size.height - size.height) / 2, size.width, size.height);
}

BOOL XPRDPDesktopPoint(CGPoint point, CGRect drawn, CGSize desktop, uint16_t *x, uint16_t *y) {
    const uint32_t dw = (uint32_t)MAX(desktop.width, 0), dh = (uint32_t)MAX(desktop.height, 0);
    if (drawn.size.width < 1 || drawn.size.height < 1 || dw == 0 || dh == 0)
        return NO;
    const double fx = (point.x - drawn.origin.x) / drawn.size.width * dw;
    const double fy = (1.0 - (point.y - drawn.origin.y) / drawn.size.height) * dh;  // desktop rows run top down
    *x = (uint16_t)MIN(MAX(fx, 0.0), (double)(dw - 1));
    *y = (uint16_t)MIN(MAX(fy, 0.0), (double)(dh - 1));
    return YES;
}

void XPRDPLayoutSize(CGSize pixels, uint32_t *width, uint32_t *height) {
    *width = MIN(MAX((uint32_t)MAX(pixels.width, 0) & ~1u, 200u), 8192u);
    *height = MIN(MAX((uint32_t)MAX(pixels.height, 0), 200u), 8192u);
}
