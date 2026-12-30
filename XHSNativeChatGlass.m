//
//  XHSNativeChatGlass.m
//  XHSNative
//
//  盲适配第一版：参考 HierarchThurs/DYKiller (MIT) 的三个通用技巧：
//    1. XHSNativeChatGlassView：锁定 setEffect:，防宿主刷回实色；Clear 高透折射 + interactive = YES
//    2. XHSNativeChatTopBlur：UIBlurEffectRegular + 垂直渐变遮罩，隐藏原生 topEdgeEffect，实现顶部渐进模糊
//    3. 不动 AutoLayout 约束，按运行时视图几何为顶栏和输入栏控件垫独立玻璃胶囊
//
#import "XHSNativeChatGlass.h"
#import "XHSNativeConfig.h"
#import "XHSNativeHelper.h"
#import <QuartzCore/QuartzCore.h>
#import <math.h>
#import <objc/runtime.h>

static char kChatStoreKey;
static char kChatTopBlurKey;

static BOOL rectIsValid(CGRect rect) {
    return !CGRectIsEmpty(rect) &&
           isfinite(rect.origin.x) && isfinite(rect.origin.y) &&
           isfinite(rect.size.width) && isfinite(rect.size.height);
}

static BOOL viewIsShown(UIView *view) {
    return view && !view.hidden && view.alpha > 0.01 &&
           CGRectGetWidth(view.bounds) > 1.0 && CGRectGetHeight(view.bounds) > 1.0;
}

static UIColor *glassTintForStyle(UIUserInterfaceStyle style) {
    if (style == UIUserInterfaceStyleDark) {
        return [UIColor colorWithWhite:0.12 alpha:0.18];
    }
    return [UIColor colorWithWhite:1.0 alpha:0.14];
}

#pragma mark - 受保护的液态玻璃视图（防止宿主主题重载把 effect 清掉）

@interface XHSNativeChatGlassView : UIVisualEffectView
- (void)applyEffect:(UIVisualEffect *)effect;
@end

@implementation XHSNativeChatGlassView
- (void)setEffect:(UIVisualEffect *)effect {}
- (void)applyEffect:(UIVisualEffect *)effect {
    [super setEffect:effect];
}
@end

#pragma mark - 顶部渐进模糊（参考 DKChatTopBlur.m）

@interface XHSNativeChatTopBlur : NSObject
@property (nonatomic, strong) UIVisualEffectView *view;
@property (nonatomic, strong) UIView *mask;
@property (nonatomic, strong) CAGradientLayer *gradient;
@property (nonatomic, weak) UIScrollView *scrollView;
@property (nonatomic, assign) BOOL savedEdgeHidden;
- (void)restore;
@end

@implementation XHSNativeChatTopBlur

- (instancetype)init {
    if ((self = [super init])) {
        _view = [[UIVisualEffectView alloc] initWithEffect:[UIBlurEffect effectWithStyle:UIBlurEffectStyleRegular]];
        _view.userInteractionEnabled = NO;
        _mask = [UIView new];
        _gradient = [CAGradientLayer layer];
        _gradient.colors = @[(id)UIColor.blackColor.CGColor, (id)UIColor.clearColor.CGColor];
        _gradient.startPoint = CGPointMake(0.5, 0.0);
        _gradient.endPoint = CGPointMake(0.5, 1.0);
        [_mask.layer addSublayer:_gradient];
    }
    return self;
}

- (void)restore {
    if (self.scrollView && [self.scrollView respondsToSelector:@selector(topEdgeEffect)]) {
        self.scrollView.topEdgeEffect.hidden = self.savedEdgeHidden;
    }
    self.scrollView = nil;
    [self.view removeFromSuperview];
}

@end

#pragma mark - 玻璃与底色槽位仓库（精简版 DKChatGlassStore）

@interface XHSNativeChatBacking : NSObject
@property (nonatomic, weak) UIView *view;
@property (nonatomic, strong) UIColor *color;
@property (nonatomic, strong) UIVisualEffect *effect;
@property (nonatomic, assign) BOOL opaque;
@end

@implementation XHSNativeChatBacking
@end

@interface XHSNativeChatSlot : NSObject
@property (nonatomic, weak) UIView *source;
@property (nonatomic, strong) XHSNativeChatGlassView *glass;
@property (nonatomic, assign) CGFloat radius;
@property (nonatomic, assign) UIUserInterfaceStyle style;
@property (nonatomic, assign) BOOL configured;
@end

@implementation XHSNativeChatSlot
@end

@interface XHSNativeChatStore : NSObject
@property (nonatomic, strong) NSMutableArray<XHSNativeChatBacking *> *backings;
@property (nonatomic, strong) NSMutableArray<XHSNativeChatSlot *> *slots;
@property (nonatomic, strong) NSMutableSet *wanted;
@property (nonatomic, assign) UIUserInterfaceStyle style;
+ (instancetype)storeForOwner:(id)owner create:(BOOL)create;
+ (void)removeStoreForOwner:(id)owner;
- (void)beginWithStyle:(UIUserInterfaceStyle)style;
- (void)end;
- (void)clearBacking:(UIView *)view;
- (void)placeGlassFor:(UIView *)source inCarrier:(UIView *)carrier frame:(CGRect)frame radius:(CGFloat)radius;
@end

@implementation XHSNativeChatStore

+ (instancetype)storeForOwner:(id)owner create:(BOOL)create {
    if (!owner) return nil;
    XHSNativeChatStore *store = objc_getAssociatedObject(owner, &kChatStoreKey);
    if (!store && create) {
        store = [XHSNativeChatStore new];
        objc_setAssociatedObject(owner, &kChatStoreKey, store, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
    return store;
}

+ (void)removeStoreForOwner:(id)owner {
    XHSNativeChatStore *store = [self storeForOwner:owner create:NO];
    if (!store) return;
    [store beginWithStyle:UIUserInterfaceStyleUnspecified];
    [store end];
    objc_setAssociatedObject(owner, &kChatStoreKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
}

- (instancetype)init {
    if ((self = [super init])) {
        _backings = [NSMutableArray array];
        _slots = [NSMutableArray array];
        _wanted = [NSMutableSet set];
    }
    return self;
}

- (void)beginWithStyle:(UIUserInterfaceStyle)style {
    self.style = style;
    [self.wanted removeAllObjects];
    [CATransaction begin];
    [CATransaction setDisableActions:YES];
}

- (void)end {
    for (XHSNativeChatSlot *slot in self.slots.copy) {
        if ([self.wanted containsObject:slot]) continue;
        [slot.glass removeFromSuperview];
        [self.slots removeObject:slot];
    }
    for (XHSNativeChatBacking *backing in self.backings.copy) {
        if ([self.wanted containsObject:backing]) continue;
        UIView *view = backing.view;
        if (view) {
            if ([view.backgroundColor isEqual:UIColor.clearColor]) view.backgroundColor = backing.color;
            if (backing.opaque && !view.opaque) view.opaque = YES;
            if ([view isKindOfClass:UIVisualEffectView.class] && !((UIVisualEffectView *)view).effect && backing.effect) {
                ((UIVisualEffectView *)view).effect = backing.effect;
            }
        }
        [self.backings removeObject:backing];
    }
    [self.wanted removeAllObjects];
    [CATransaction commit];
}

- (void)clearBacking:(UIView *)view {
    if (!view || [view isKindOfClass:XHSNativeChatGlassView.class]) return;
    XHSNativeChatBacking *backing = nil;
    for (XHSNativeChatBacking *item in self.backings) {
        if (item.view == view) { backing = item; break; }
    }
    if (!backing) {
        backing = [XHSNativeChatBacking new];
        backing.view = view;
        backing.color = view.backgroundColor;
        backing.opaque = view.opaque;
        [self.backings addObject:backing];
    }
    [self.wanted addObject:backing];
    if (view.backgroundColor && ![view.backgroundColor isEqual:UIColor.clearColor]) backing.color = view.backgroundColor;
    if (view.opaque) backing.opaque = YES;
    if ([view isKindOfClass:UIVisualEffectView.class]) {
        UIVisualEffectView *effectView = (UIVisualEffectView *)view;
        if (effectView.effect) {
            backing.effect = effectView.effect;
            effectView.effect = nil;
        }
    }
    if (![view.backgroundColor isEqual:UIColor.clearColor]) view.backgroundColor = UIColor.clearColor;
    if (view.opaque) view.opaque = NO;
}

- (void)placeGlassFor:(UIView *)source inCarrier:(UIView *)carrier frame:(CGRect)frame radius:(CGFloat)radius {
    if (!source || !carrier || !rectIsValid(frame)) return;
    XHSNativeChatSlot *slot = nil;
    for (XHSNativeChatSlot *item in self.slots) {
        if (item.source == source) { slot = item; break; }
    }
    if (!slot) {
        slot = [XHSNativeChatSlot new];
        slot.source = source;
        slot.glass = [[XHSNativeChatGlassView alloc] initWithFrame:CGRectZero];
        slot.glass.userInteractionEnabled = NO;
        [self.slots addObject:slot];
    }
    [self.wanted addObject:slot];

    if (slot.glass.superview != carrier) {
        [carrier insertSubview:slot.glass atIndex:0];
    } else if (carrier.subviews.firstObject != slot.glass) {
        BOOL atBack = YES;
        for (UIView *sub in carrier.subviews) {
            if (sub == slot.glass) break;
            if (![sub isKindOfClass:XHSNativeChatGlassView.class]) { atBack = NO; break; }
        }
        if (!atBack) [carrier insertSubview:slot.glass atIndex:0];
    }

    if (!CGRectEqualToRect(slot.glass.frame, frame)) slot.glass.frame = frame;

    if (!slot.configured || fabs(slot.radius - radius) > 0.5) {
        slot.radius = radius;
        UICornerRadius *fixed = [UICornerRadius fixedRadius:radius];
        slot.glass.cornerConfiguration = [UICornerConfiguration configurationWithUniformRadius:fixed];
    }
    if (!slot.configured || slot.style != self.style) {
        slot.style = self.style;
        UIGlassEffect *effect = [UIGlassEffect effectWithStyle:UIGlassEffectStyleClear];
        effect.interactive = YES;
        effect.tintColor = glassTintForStyle(self.style);
        [slot.glass applyEffect:effect];
    }
    slot.configured = YES;
}

@end

#pragma mark - 通用视图查找辅助

static void findLargestScrollView(UIView *view, UIView *root, UIScrollView **best, int depth) {
    if (!view || depth > 8) return;
    if ([view isKindOfClass:UIScrollView.class] && viewIsShown(view)) {
        UIScrollView *scroll = (UIScrollView *)view;
        CGRect f = [root convertRect:scroll.bounds fromView:scroll];
        BOOL bigEnough = CGRectGetWidth(f) > CGRectGetWidth(root.bounds) * 0.7 &&
                         CGRectGetHeight(f) > CGRectGetHeight(root.bounds) * 0.35;
        BOOL vertical = !scroll.pagingEnabled || scroll.contentSize.width <= CGRectGetWidth(scroll.bounds) + 1.0;
        if (bigEnough && vertical) {
            if (!*best || CGRectGetHeight(scroll.bounds) > CGRectGetHeight((*best).bounds)) {
                *best = scroll;
            }
        }
    }
    for (UIView *sub in view.subviews) {
        findLargestScrollView(sub, root, best, depth + 1);
    }
}

static UIView *findTopBarInRoot(UIView *root, UIViewController *vc) {
    if (vc.navigationController && !vc.navigationController.navigationBarHidden) {
        UINavigationBar *navBar = vc.navigationController.navigationBar;
        if (viewIsShown(navBar) && navBar.window == root.window) return navBar;
    }
    CGFloat safeTop = root.safeAreaInsets.top;
    for (UIView *sub in root.subviews) {
        if (!viewIsShown(sub) || [sub isKindOfClass:XHSNativeChatGlassView.class]) continue;
        CGRect f = sub.frame;
        if (CGRectGetMinY(f) > safeTop + 12.0 || CGRectGetWidth(f) < CGRectGetWidth(root.bounds) * 0.85) continue;
        if (CGRectGetHeight(f) < 36.0 || CGRectGetHeight(f) > safeTop + 88.0) continue;
        NSString *name = NSStringFromClass(sub.class);
        if ([name containsString:@"Nav"] || [name containsString:@"TopBar"] || [name containsString:@"Header"]) {
            return sub;
        }
    }
    return nil;
}

static void syncTopBlur(UIView *owner, UIView *parent, UIView *bar, UIScrollView *scroll,
                        UIUserInterfaceStyle style, BOOL wanted) {
    XHSNativeChatTopBlur *blur = objc_getAssociatedObject(owner, &kChatTopBlurKey);
    if (!wanted || !parent || !bar || !scroll) {
        [blur restore];
        objc_setAssociatedObject(owner, &kChatTopBlurKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        return;
    }
    UIView *listContainer = scroll;
    while (listContainer.superview && listContainer.superview != parent) {
        listContainer = listContainer.superview;
    }
    if (listContainer.superview != parent) return;

    if (!blur) {
        blur = [XHSNativeChatTopBlur new];
        objc_setAssociatedObject(owner, &kChatTopBlurKey, blur, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
    if (blur.scrollView != scroll) {
        [blur restore];
        blur.scrollView = scroll;
        if ([scroll respondsToSelector:@selector(topEdgeEffect)]) {
            blur.savedEdgeHidden = scroll.topEdgeEffect.hidden;
        }
    }
    [UIView performWithoutAnimation:^{
        if ([scroll respondsToSelector:@selector(topEdgeEffect)]) {
            scroll.topEdgeEffect.hidden = YES;
        }
        blur.view.overrideUserInterfaceStyle = style;
        CGFloat top = CGRectGetMinY(parent.bounds);
        CGFloat bottom = [bar convertPoint:CGPointMake(0.0, CGRectGetMaxY(bar.bounds)) toView:parent].y;
        CGFloat height = MAX(0.0, bottom - top);
        CGRect frame = CGRectMake(CGRectGetMinX(parent.bounds), top, CGRectGetWidth(parent.bounds), height);
        if (!CGRectEqualToRect(blur.view.frame, frame)) blur.view.frame = frame;
        if (!CGRectEqualToRect(blur.mask.frame, blur.view.bounds) || !blur.view.maskView) {
            blur.mask.frame = blur.view.bounds;
            blur.gradient.frame = blur.mask.bounds;
            blur.view.maskView = blur.mask;
        }
        [parent insertSubview:blur.view aboveSubview:listContainer];
    }];
}

static void collectInputItems(UIView *view, UIView *root, NSMutableArray<UIView *> *inputs,
                              NSMutableArray<UIView *> *buttons, XHSNativeChatStore *store,
                              CGFloat barWidth, int depth) {
    if (!view || depth > 7 || [view isKindOfClass:XHSNativeChatGlassView.class]) return;
    if (!viewIsShown(view)) return;

    NSString *name = NSStringFromClass(view.class);
    BOOL isInput = [view isKindOfClass:UITextView.class] ||
                   [view isKindOfClass:UITextField.class] ||
                   [name containsString:@"GrowingText"] ||
                   [name containsString:@"AudioInput"] ||
                   [name containsString:@"InputField"];

    if (isInput) {
        [inputs addObject:view];
        return;
    }

    CGRect f = [root convertRect:view.bounds fromView:view];
    BOOL isCompactControl = [view isKindOfClass:UIControl.class] &&
                            CGRectGetWidth(f) >= 22.0 && CGRectGetWidth(f) <= 64.0 &&
                            CGRectGetHeight(f) >= 22.0 && CGRectGetHeight(f) <= 64.0;
    if (isCompactControl) {
        [buttons addObject:view];
        return;
    }

    if ([view isKindOfClass:UIImageView.class] || [view isKindOfClass:UILabel.class]) return;

    // 清理满宽背景条、原生模糊底板
    if (CGRectGetWidth(f) >= barWidth * 0.92 || [view isKindOfClass:UIVisualEffectView.class]) {
        [store clearBacking:view];
    }

    for (UIView *sub in view.subviews) {
        collectInputItems(sub, root, inputs, buttons, store, barWidth, depth + 1);
    }
}

static void collectTopBarControls(UIView *view, UIView *bar, NSMutableArray<UIView *> *controls,
                                  NSMutableArray<UIView *> *titles, XHSNativeChatStore *store, int depth) {
    if (!view || depth > 5 || [view isKindOfClass:XHSNativeChatGlassView.class] || !viewIsShown(view)) return;
    CGRect f = [bar convertRect:view.bounds fromView:view];

    if ([view isKindOfClass:UIControl.class] && CGRectGetWidth(f) >= 22.0 && CGRectGetHeight(f) >= 22.0 && CGRectGetWidth(f) <= 130.0) {
        [controls addObject:view];
        return;
    }
    NSString *name = NSStringFromClass(view.class);
    BOOL isTitleGroup = [view isKindOfClass:UILabel.class] ||
                        [name containsString:@"Title"] ||
                        [name containsString:@"Avatar"];
    if (isTitleGroup && CGRectGetWidth(f) >= 24.0 && CGRectGetHeight(f) >= 16.0 &&
        fabs(CGRectGetMidX(f) - CGRectGetMidX(bar.bounds)) < CGRectGetWidth(bar.bounds) * 0.25) {
        [titles addObject:view];
        return;
    }
    if (CGRectGetWidth(f) >= CGRectGetWidth(bar.bounds) * 0.85 || [view isKindOfClass:UIVisualEffectView.class]) {
        [store clearBacking:view];
    }
    for (UIView *sub in view.subviews) {
        collectTopBarControls(sub, bar, controls, titles, store, depth + 1);
    }
}


#pragma mark - 临时调试：三指长按导出当前页面视图层级到剪贴板

static char kChatExporterKey;

static NSString *shortColorDesc(UIColor *color) {
    if (!color) return @"nil";
    CGFloat r = 0, g = 0, b = 0, a = 0;
    if ([color getRed:&r green:&g blue:&b alpha:&a]) {
        if (a < 0.01) return @"clear";
        return [NSString stringWithFormat:@"rgba(%.2f,%.2f,%.2f,%.2f)", r, g, b, a];
    }
    CGFloat w = 0;
    if ([color getWhite:&w alpha:&a]) {
        if (a < 0.01) return @"clear";
        return [NSString stringWithFormat:@"w=%.2f,a=%.2f", w, a];
    }
    return @"color";
}

static NSString *shortTextOf(UIView *view) {
    NSString *s = nil;
    if ([view isKindOfClass:UILabel.class]) s = ((UILabel *)view).text;
    else if ([view isKindOfClass:UITextField.class]) s = ((UITextField *)view).placeholder ?: ((UITextField *)view).text;
    else if ([view isKindOfClass:UITextView.class]) s = ((UITextView *)view).text;
    else if ([view isKindOfClass:UIButton.class]) s = ((UIButton *)view).currentTitle;
    if (!s.length) return nil;
    s = [[s stringByReplacingOccurrencesOfString:@"\n" withString:@" "] stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceCharacterSet];
    if (s.length > 20) s = [[s substringToIndex:20] stringByAppendingString:@"…"];
    return s;
}

static void dumpViewTree(UIView *view, UIView *root, NSMutableString *out, int depth, NSUInteger *lines) {
    if (!view || depth > 7 || *lines > 220) return;
    (*lines)++;
    NSMutableString *indent = [NSMutableString string];
    for (int i = 0; i < depth; i++) [indent appendString:@"  "];

    CGRect f = [root convertRect:view.bounds fromView:view];
    NSMutableString *line = [NSMutableString stringWithFormat:@"%@%@ [%.0f,%.0f %.0fx%.0f] bg=%@",
                             indent, NSStringFromClass(view.class),
                             f.origin.x, f.origin.y, f.size.width, f.size.height,
                             shortColorDesc(view.backgroundColor)];
    if (view.hidden) [line appendString:@" HIDDEN"];
    if (view.alpha < 0.99) [line appendFormat:@" a=%.2f", view.alpha];
    if (view.clipsToBounds) [line appendString:@" clips"];
    if (!view.userInteractionEnabled) [line appendString:@" !ux"];
    if ([view isKindOfClass:XHSNativeChatGlassView.class]) {
        [line appendString:@" [XHSGlass]"];
        [out appendFormat:@"%@\n", line];
        return;
    }
    if ([view isKindOfClass:UIVisualEffectView.class]) {
        UIVisualEffect *eff = ((UIVisualEffectView *)view).effect;
        [line appendFormat:@" eff=%@", eff ? NSStringFromClass(eff.class) : @"nil"];
    }
    if ([view isKindOfClass:UIScrollView.class]) {
        UIScrollView *sv = (UIScrollView *)view;
        [line appendFormat:@" cs=(%.0f,%.0f) ci=(%.0f,%.0f,%.0f,%.0f) ai=(%.0f,%.0f,%.0f,%.0f)",
         sv.contentSize.width, sv.contentSize.height,
         sv.contentInset.top, sv.contentInset.left, sv.contentInset.bottom, sv.contentInset.right,
         sv.adjustedContentInset.top, sv.adjustedContentInset.left, sv.adjustedContentInset.bottom, sv.adjustedContentInset.right];
    }
    NSString *txt = shortTextOf(view);
    if (txt.length) [line appendFormat:@" txt=\"%@\"", txt];
    [out appendFormat:@"%@\n", line];

    // 大列表/表情条里的 cell 不展开，避免刷屏；横向滚动条最多看前 1 个 cell
    if ([view isKindOfClass:UITableViewCell.class] || [view isKindOfClass:UICollectionViewCell.class]) {
        return;
    }
    BOOL isScroll = [view isKindOfClass:UITableView.class] || [view isKindOfClass:UICollectionView.class];
    NSUInteger cellShown = 0;
    for (UIView *sub in view.subviews) {
        if (isScroll && ([sub isKindOfClass:UITableViewCell.class] || [sub isKindOfClass:UICollectionViewCell.class])) {
            if (cellShown >= 1) continue;
            cellShown++;
        }
        dumpViewTree(sub, root, out, depth + 1, lines);
    }
}

@interface XHSNativeHierarchyExporter : NSObject
@property (nonatomic, weak) UIViewController *owner;
- (void)handleLongPress:(UILongPressGestureRecognizer *)gesture;
@end

@implementation XHSNativeHierarchyExporter

- (void)handleLongPress:(UILongPressGestureRecognizer *)gesture {
    if (gesture.state != UIGestureRecognizerStateBegan) return;
    UIViewController *vc = self.owner;
    if (!vc.isViewLoaded || !vc.view.window) return;

    UIView *root = vc.view;
    UIEdgeInsets sa = root.safeAreaInsets;
    NSMutableString *out = [NSMutableString string];
    [out appendFormat:@"=== %@ ===\n", NSStringFromClass(vc.class)];
    [out appendFormat:@"bounds=%.0fx%.0f safeArea=(%.0f,%.0f,%.0f,%.0f) style=%ld\n",
     root.bounds.size.width, root.bounds.size.height,
     sa.top, sa.left, sa.bottom, sa.right,
     (long)root.traitCollection.userInterfaceStyle];
    if (vc.navigationController) {
        UINavigationBar *nb = vc.navigationController.navigationBar;
        CGRect nf = [root convertRect:nb.bounds fromView:nb];
        [out appendFormat:@"navBar hidden=%d frame=[%.0f,%.0f %.0fx%.0f] bg=%@\n",
         vc.navigationController.navigationBarHidden,
         nf.origin.x, nf.origin.y, nf.size.width, nf.size.height,
         shortColorDesc(nb.backgroundColor)];
    }
    NSMutableArray<NSString *> *childNames = [NSMutableArray array];
    for (UIViewController *child in vc.childViewControllers) {
        [childNames addObject:NSStringFromClass(child.class)];
    }
    if (childNames.count) {
        [out appendFormat:@"children=%@\n", [childNames componentsJoinedByString:@", "]];
    }
    NSUInteger lines = 0;
    dumpViewTree(root, root, out, 0, &lines);
    UIPasteboard.generalPasteboard.string = out;

    UIAlertController *alert = [UIAlertController alertControllerWithTitle:@"已复制视图层级"
                                                                   message:[NSString stringWithFormat:@"共 %lu 行，直接粘贴发我即可。", (unsigned long)lines]
                                                            preferredStyle:UIAlertControllerStyleAlert];
    [alert addAction:[UIAlertAction actionWithTitle:@"好" style:UIAlertActionStyleDefault handler:nil]];
    [vc presentViewController:alert animated:YES completion:nil];
}

@end

#pragma mark - 公开入口

@implementation XHSNativeChatGlass

+ (void)syncChatController:(UIViewController *)controller {
    [self installExporterOnController:controller];
    if (![XHSNativeHelper supportsGlass] || !controller.isViewLoaded || !controller.view.window) return;
    BOOL enabled = [XHSNativeConfig.shared boolForKey:kXHSNativeGlassChat];
    if (!enabled) {
        syncTopBlur(controller, nil, nil, nil, UIUserInterfaceStyleUnspecified, NO);
        [XHSNativeChatStore removeStoreForOwner:controller];
        return;
    }

    UIView *root = controller.view;
    UIView *bar = findTopBarInRoot(root, controller);
    UIScrollView *scroll = nil;
    findLargestScrollView(root, root, &scroll, 0);

    UIUserInterfaceStyle style = root.traitCollection.userInterfaceStyle;
    syncTopBlur(controller, root, bar, scroll, style, (bar != nil && scroll != nil));

    if (!bar) return;
    // 只接管小红书自定义顶栏（系统 UINavigationBar 自身在 iOS 26+ 已自带玻璃胶囊，避免重复叠）
    if ([bar isKindOfClass:UINavigationBar.class]) return;

    XHSNativeChatStore *store = [XHSNativeChatStore storeForOwner:controller create:YES];
    [store beginWithStyle:style];
    [store clearBacking:bar];

    NSMutableArray<UIView *> *controls = [NSMutableArray array];
    NSMutableArray<UIView *> *titles = [NSMutableArray array];
    collectTopBarControls(bar, bar, controls, titles, store, 0);

    for (UIView *control in controls) {
        [store clearBacking:control];
        CGRect f = [bar convertRect:control.bounds fromView:control];
        CGRect plate = CGRectInset(f, -4.0, -4.0);
        CGFloat radius = MIN(CGRectGetWidth(plate), CGRectGetHeight(plate)) * 0.5;
        [store placeGlassFor:control inCarrier:bar frame:plate radius:radius];
    }

    if (titles.count) {
        CGRect span = CGRectNull;
        for (UIView *item in titles) {
            CGRect f = [bar convertRect:item.bounds fromView:item];
            span = CGRectUnion(span, f);
        }
        if (rectIsValid(span)) {
            CGRect plate = CGRectInset(span, -10.0, -4.0);
            CGFloat radius = MIN(CGRectGetHeight(plate) * 0.5, 22.0);
            [store placeGlassFor:titles.firstObject inCarrier:bar frame:plate radius:radius];
        }
    }
    [store end];
}

+ (void)syncInputBarController:(UIViewController *)controller {
    if (![XHSNativeHelper supportsGlass] || !controller.isViewLoaded || !controller.view.window) return;
    BOOL enabled = [XHSNativeConfig.shared boolForKey:kXHSNativeGlassChat];
    if (!enabled) {
        [XHSNativeChatStore removeStoreForOwner:controller];
        return;
    }

    UIView *root = controller.view;
    if (!viewIsShown(root)) return;

    UIUserInterfaceStyle style = root.traitCollection.userInterfaceStyle;
    XHSNativeChatStore *store = [XHSNativeChatStore storeForOwner:controller create:YES];
    [store beginWithStyle:style];

    NSMutableArray<UIView *> *inputs = [NSMutableArray array];
    NSMutableArray<UIView *> *buttons = [NSMutableArray array];
    collectInputItems(root, root, inputs, buttons, store, CGRectGetWidth(root.bounds), 0);

    // 清理输入条同级下方的原生实色底板
    UIView *parent = root.superview;
    if (parent) {
        for (UIView *sibling in parent.subviews) {
            if (sibling == root || [sibling isKindOfClass:XHSNativeChatGlassView.class]) continue;
            if (![sibling isKindOfClass:UIVisualEffectView.class]) continue;
            if (CGRectGetWidth(sibling.bounds) >= CGRectGetWidth(root.bounds) * 0.9 &&
                CGRectIntersectsRect(sibling.frame, root.frame)) {
                [store clearBacking:sibling];
            }
        }
    }

    for (UIView *input in inputs) {
        [store clearBacking:input];
        if (input.superview && input.superview != root) {
            CGRect sf = [root convertRect:input.superview.bounds fromView:input.superview];
            if (CGRectGetWidth(sf) < CGRectGetWidth(root.bounds) * 0.85) {
                [store clearBacking:input.superview];
            }
        }
        CGRect f = [root convertRect:input.bounds fromView:input];
        // 多行输入框拉高时两端仍保持单行胶囊圆角（参考 DKChatInputGlass.xm:99）
        CGFloat radius = MIN(CGRectGetHeight(f), 44.0) * 0.5;
        [store placeGlassFor:input inCarrier:root frame:CGRectInset(f, -2.0, -2.0) radius:radius];
    }

    for (UIView *button in buttons) {
        [store clearBacking:button];
        CGRect f = [root convertRect:button.bounds fromView:button];
        CGRect plate = CGRectInset(f, -3.0, -3.0);
        CGFloat radius = MIN(CGRectGetWidth(plate), CGRectGetHeight(plate)) * 0.5;
        [store placeGlassFor:button inCarrier:root frame:plate radius:radius];
    }

    [store end];
}


+ (void)installExporterOnController:(UIViewController *)controller {
    if (!controller.isViewLoaded || objc_getAssociatedObject(controller, &kChatExporterKey)) return;
    XHSNativeHierarchyExporter *exporter = [XHSNativeHierarchyExporter new];
    exporter.owner = controller;
    UILongPressGestureRecognizer *press = [[UILongPressGestureRecognizer alloc] initWithTarget:exporter action:@selector(handleLongPress:)];
    press.numberOfTouchesRequired = 3;
    press.minimumPressDuration = 0.8;
    press.cancelsTouchesInView = NO;
    [controller.view addGestureRecognizer:press];
    objc_setAssociatedObject(controller, &kChatExporterKey, exporter, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
}

@end
