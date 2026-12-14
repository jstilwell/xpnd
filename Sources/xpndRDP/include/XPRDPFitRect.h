#import <CoreGraphics/CoreGraphics.h>
#import <Foundation/Foundation.h>

/// Where a desktop of `desktop` pixels is drawn in `bounds`: as large as fits with its aspect ratio
/// kept, centred (the rest is letterbox). `bounds` itself when either size is empty.
CGRect XPRDPFitRect(CGSize desktop, CGRect bounds) NS_SWIFT_NAME(XPRDPFitRect(desktop:in:));

/// The desktop pixel under `point`, in a view (y up) that draws a `desktop`-pixel desktop into `drawn`: proportional
/// within the image, and clamped to its edge, so a point in the letterbox maps to the nearest pixel. NO, with `x` and
/// `y` untouched, when `drawn` is under a point or `desktop` is empty.
BOOL XPRDPDesktopPoint(CGPoint point, CGRect drawn, CGSize desktop, uint16_t *x, uint16_t *y)
    NS_SWIFT_NAME(XPRDPDesktopPoint(_:drawn:desktop:x:y:));

/// A Display Control monitor size from `pixels`: an even width, and both within 200–8192 (MS-RDPEDISP 2.2.2.2.1).
void XPRDPLayoutSize(CGSize pixels, uint32_t *width, uint32_t *height) NS_SWIFT_NAME(XPRDPLayoutSize(_:width:height:));
