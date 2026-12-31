//
//  XHSNativeChatGlass.m
//  XHSNative
//
//  v5 精准适配：
//    - P1 (XYPMChatViewController / XYPMChatBaseViewController)：
//        1. 清理 XYMessageUIKit.EmojiBackgroundPreviewView 底部固态遮挡层
//        2. 将聊天 UITableView 从 [0,118 440x706] 全屏穿透扩展，并用 contentInset 保住首尾消息
//        3. ConversationNavigationBar：左右按钮统一 44x44 圆形 Clear 玻璃；顶栏标题定位到内层内容
//           UIStackView，按设置切换「默认靠左 / 并排紧凑居中 / 叠放居中」，不碰 AutoLayout 约束
//        4. QuickOperationBarView：每个快捷表情 Cell 独立 Clear 玻璃胶囊 + 按压反馈
//        5. XYPMMessageShortcutBarBaseContentView：3 个 28x28 图标外包 40x40 圆形 Clear 玻璃，
//           输入框容器 XYPMMessageShortcutBarTextContainerView 包 Clear 胶囊玻璃
//        6. 顶部渐进模糊 XHSNativeChatTopBlur（UIBlurEffectStyleRegular + 垂直渐变遮罩）
//    - P2 (XYPMMessageCenterViewController)：
//        1. 开启 edgesForExtendedLayout |= UIRectEdgeTop + extendedLayoutIncludesOpaqueBars
//        2. 清理 navigationBar 实色背景与阴影
//        3. 挂载顶部渐进模糊 XHSNativeChatTopBlur
//
#import "XHSNativeChatGlass.h"
#import "XHSNativeConfig.h"
#import "XHSNativeHelper.h"
#import <QuartzCore/QuartzCore.h>
#import <math.h>
#import <objc/message.h>
#import <objc/runtime.h>

static char kChatStoreKey;
static char kInputStoreKey;
static char kChatTopBlurKey;
static char kChatTouchKey;
static char kChatInsetSavedKey;
static char kChatOrigBottomInsetKey;
static char kChatOrigTopInsetKey;
static char kChatCellGlassKey;
static char kChatOrigTransformKey;
static char kChatAvatarProxyKey;
static char kChatPopStateKey;
static char kChatManagedTableRefsKey;
static char kChatKeyboardObsKey;
static char kChatOrigStackAlignKey;
static char kChatOrigLabelAlignKey;

static BOOL rectIsValid(CGRect rect) {
    return !CGRectIsEmpty(rect) &&
           isfinite(rect.origin.x) && isfinite(rect.origin.y) &&
           isfinite(rect.size.width) && isfinite(rect.size.height);
}

static BOOL viewIsShown(UIView *view) {
    return view && !view.hidden && view.alpha > 0.01 &&
           CGRectGetWidth(view.bounds) > 1.0 && CGRectGetHeight(view.bounds) > 1.0;
}

static BOOL colorIsVisible(UIColor *color) {
    if (!color || [color isEqual:UIColor.clearColor]) return NO;
    CGFloat alpha = 0.0;
    if ([color getRed:NULL green:NULL blue:NULL alpha:&alpha]) return alpha > 0.02;
    if ([color getWhite:NULL alpha:&alpha]) return alpha > 0.02;
    return YES;
}

static UIColor *glassTintForStyle(UIUserInterfaceStyle style) {
    if (style == UIUserInterfaceStyleDark) {
        return [UIColor colorWithWhite:0.14 alpha:0.16];
    }
    return [UIColor colorWithWhite:1.0 alpha:0.24];
}

static NSString *classNameOf(id obj) {
    return obj ? NSStringFromClass([obj class]) : @"";
}

#pragma mark - 受保护的液态玻璃视图（锁定 setEffect:，防宿主主题重载刷回实色）

@interface XHSNativeChatGlassView : UIVisualEffectView
@property (nonatomic, strong) UIView *sheenView;
- (void)applyEffect:(UIVisualEffect *)effect;
- (void)setPressed:(BOOL)pressed compact:(BOOL)compact;
@end

@implementation XHSNativeChatGlassView

- (instancetype)initWithFrame:(CGRect)frame {
    if ((self = [super initWithFrame:frame])) {
        self.userInteractionEnabled = NO;
        _sheenView = [[UIView alloc] initWithFrame:self.bounds];
        _sheenView.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
        _sheenView.userInteractionEnabled = NO;
        _sheenView.backgroundColor = [UIColor colorWithWhite:1.0 alpha:0.14];
        _sheenView.alpha = 0.0;
        [self.contentView addSubview:_sheenView];
    }
    return self;
}

- (void)layoutSubviews {
    [super layoutSubviews];
    if (!CGRectEqualToRect(self.sheenView.frame, self.contentView.bounds)) {
        self.sheenView.frame = self.contentView.bounds;
    }
}

- (void)setEffect:(UIVisualEffect *)effect {}

- (void)applyEffect:(UIVisualEffect *)effect {
    [super setEffect:effect];
}

- (void)setPressed:(BOOL)pressed compact:(BOOL)compact {
    CGFloat scale = compact ? 1.07 : 1.025;
    if (pressed) {
        [UIView animateWithDuration:0.16
                              delay:0.0
             usingSpringWithDamping:0.72
              initialSpringVelocity:0.6
                            options:UIViewAnimationOptionBeginFromCurrentState | UIViewAnimationOptionAllowUserInteraction
                         animations:^{
            self.transform = CGAffineTransformMakeScale(scale, scale);
            self.sheenView.alpha = 1.0;
        } completion:nil];
    } else {
        [UIView animateWithDuration:0.36
                              delay:0.0
             usingSpringWithDamping:0.58
              initialSpringVelocity:0.45
                            options:UIViewAnimationOptionBeginFromCurrentState | UIViewAnimationOptionAllowUserInteraction
                         animations:^{
            self.transform = CGAffineTransformIdentity;
            self.sheenView.alpha = 0.0;
        } completion:nil];
    }
}

@end

#pragma mark - 轻量按压反馈转发（不拦截原生点击、长按与滑动）

@interface XHSNativeChatTouchFeedback : NSObject <UIGestureRecognizerDelegate>
@property (nonatomic, weak) XHSNativeChatGlassView *glass;
@property (nonatomic, weak) UIView *target;
@property (nonatomic, strong) UILongPressGestureRecognizer *gesture;
@property (nonatomic, assign) BOOL compact;
- (void)handlePress:(UILongPressGestureRecognizer *)gesture;
@end

@implementation XHSNativeChatTouchFeedback

- (void)handlePress:(UILongPressGestureRecognizer *)gesture {
    XHSNativeChatGlassView *glass = self.glass;
    if (!glass) return;
    if (gesture.state == UIGestureRecognizerStateBegan) {
        [glass setPressed:YES compact:self.compact];
    } else if (gesture.state == UIGestureRecognizerStateEnded ||
               gesture.state == UIGestureRecognizerStateCancelled ||
               gesture.state == UIGestureRecognizerStateFailed) {
        [glass setPressed:NO compact:self.compact];
    }
}

- (BOOL)gestureRecognizer:(UIGestureRecognizer *)gestureRecognizer
shouldRecognizeSimultaneouslyWithGestureRecognizer:(UIGestureRecognizer *)otherGestureRecognizer {
    return YES;
}

@end

static void attachTouchFeedback(UIView *target, XHSNativeChatGlassView *glass, BOOL compact) {
    if (!target || !glass) return;
    XHSNativeChatTouchFeedback *feedback = objc_getAssociatedObject(target, &kChatTouchKey);
    if (!feedback) {
        feedback = [XHSNativeChatTouchFeedback new];
        UILongPressGestureRecognizer *press = [[UILongPressGestureRecognizer alloc] initWithTarget:feedback action:@selector(handlePress:)];
        press.minimumPressDuration = 0.0;
        press.allowableMovement = 18.0;
        press.cancelsTouchesInView = NO;
        press.delaysTouchesBegan = NO;
        press.delaysTouchesEnded = NO;
        press.delegate = feedback;
        feedback.gesture = press;
        feedback.target = target;
        [target addGestureRecognizer:press];
        objc_setAssociatedObject(target, &kChatTouchKey, feedback, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
    feedback.glass = glass;
    feedback.compact = compact;
}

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
        _view = [[UIVisualEffectView alloc] initWithEffect:[UIBlurEffect effectWithStyle:UIBlurEffectStyleSystemUltraThinMaterial]];
        _view.userInteractionEnabled = NO;
        _mask = [UIView new];
        _gradient = [CAGradientLayer layer];
        _gradient.colors = @[(id)[UIColor.blackColor colorWithAlphaComponent:0.72].CGColor,
                             (id)[UIColor.blackColor colorWithAlphaComponent:0.42].CGColor,
                             (id)[UIColor.blackColor colorWithAlphaComponent:0.20].CGColor,
                             (id)[UIColor.blackColor colorWithAlphaComponent:0.08].CGColor,
                             (id)[UIColor.blackColor colorWithAlphaComponent:0.02].CGColor,
                             (id)UIColor.clearColor.CGColor];
        _gradient.locations = @[@0.0, @0.28, @0.52, @0.72, @0.88, @1.0];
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

#pragma mark - 玻璃与底色槽位仓库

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
+ (instancetype)storeForOwner:(id)owner key:(const void *)key create:(BOOL)create;
+ (instancetype)storeForOwner:(id)owner create:(BOOL)create;
+ (void)removeStoreForOwner:(id)owner key:(const void *)key;
+ (void)removeStoreForOwner:(id)owner;
- (void)beginWithStyle:(UIUserInterfaceStyle)style;
- (void)end;
- (void)clearBacking:(UIView *)view;
- (XHSNativeChatGlassView *)placeGlassFor:(UIView *)source
                                inCarrier:(UIView *)carrier
                                    frame:(CGRect)frame
                                   radius:(CGFloat)radius;
@end

@implementation XHSNativeChatStore

+ (instancetype)storeForOwner:(id)owner key:(const void *)key create:(BOOL)create {
    if (!owner || !key) return nil;
    XHSNativeChatStore *store = objc_getAssociatedObject(owner, key);
    if (!store && create) {
        store = [XHSNativeChatStore new];
        objc_setAssociatedObject(owner, key, store, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
    return store;
}

+ (instancetype)storeForOwner:(id)owner create:(BOOL)create {
    return [self storeForOwner:owner key:&kChatStoreKey create:create];
}

+ (void)removeStoreForOwner:(id)owner key:(const void *)key {
    XHSNativeChatStore *store = [self storeForOwner:owner key:key create:NO];
    if (!store) return;
    [store beginWithStyle:UIUserInterfaceStyleUnspecified];
    [store end];
    objc_setAssociatedObject(owner, key, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
}

+ (void)removeStoreForOwner:(id)owner {
    [self removeStoreForOwner:owner key:&kChatStoreKey];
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

- (XHSNativeChatGlassView *)placeGlassFor:(UIView *)source
                                inCarrier:(UIView *)carrier
                                    frame:(CGRect)frame
                                   radius:(CGFloat)radius {
    if (!source || !carrier || !rectIsValid(frame)) return nil;
    XHSNativeChatSlot *slot = nil;
    for (XHSNativeChatSlot *item in self.slots) {
        if (item.source == source) { slot = item; break; }
    }
    if (!slot) {
        slot = [XHSNativeChatSlot new];
        slot.source = source;
        slot.glass = [[XHSNativeChatGlassView alloc] initWithFrame:CGRectZero];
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

    // 重置 transform 后再写 frame，避免按压动画期间 frame 被缩放污染
    BOOL frameChanged = !CGRectEqualToRect(slot.glass.bounds, CGRectMake(0, 0, frame.size.width, frame.size.height)) ||
                        !CGPointEqualToPoint(slot.glass.center, CGPointMake(CGRectGetMidX(frame), CGRectGetMidY(frame)));
    if (frameChanged) {
        slot.glass.bounds = CGRectMake(0, 0, frame.size.width, frame.size.height);
        slot.glass.center = CGPointMake(CGRectGetMidX(frame), CGRectGetMidY(frame));
    }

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
    return slot.glass;
}

@end

#pragma mark - 视图查找辅助（针对真机 Dump 的精确类名）

static UIView *findDescendantWithClassFragment(UIView *root, NSString *fragment, int depth) {
    if (!root || depth > 8 || !fragment.length) return nil;
    if ([classNameOf(root) containsString:fragment]) return root;
    for (UIView *sub in root.subviews) {
        UIView *found = findDescendantWithClassFragment(sub, fragment, depth + 1);
        if (found) return found;
    }
    return nil;
}

static void collectDescendantsWithClassFragment(UIView *root, NSString *fragment,
                                                NSMutableArray<UIView *> *out, int depth) {
    if (!root || depth > 8 || !fragment.length) return;
    if ([classNameOf(root) containsString:fragment]) {
        [out addObject:root];
        return;
    }
    for (UIView *sub in root.subviews) {
        collectDescendantsWithClassFragment(sub, fragment, out, depth + 1);
    }
}

static void findPrimaryTableView(UIView *view, UIView *root, UITableView **best, int depth) {
    if (!view || depth > 6) return;
    if ([view isKindOfClass:UITableView.class] && viewIsShown(view)) {
        UITableView *table = (UITableView *)view;
        CGRect f = [root convertRect:table.bounds fromView:table];
        if (CGRectGetWidth(f) > CGRectGetWidth(root.bounds) * 0.75 &&
            CGRectGetHeight(f) > CGRectGetHeight(root.bounds) * 0.35) {
            if (!*best || CGRectGetHeight(table.bounds) > CGRectGetHeight((*best).bounds)) {
                *best = table;
            }
        }
        return;
    }
    for (UIView *sub in view.subviews) {
        findPrimaryTableView(sub, root, best, depth + 1);
    }
}

static void syncTopBlur(UIView *owner, UIView *parent, UIView *bar, UIScrollView *scroll,
                        UIUserInterfaceStyle style, CGFloat forcedBottom, BOOL wanted) {
    XHSNativeChatTopBlur *blur = objc_getAssociatedObject(owner, &kChatTopBlurKey);
    if (!wanted || !parent || !scroll) {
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
        CGFloat bottom = forcedBottom;
        if (bottom <= 0.0 && bar) {
            bottom = [bar convertPoint:CGPointMake(0.0, CGRectGetMaxY(bar.bounds)) toView:parent].y;
        }
        CGFloat height = MAX(0.0, bottom - top);
        CGRect frame = CGRectMake(CGRectGetMinX(parent.bounds), top, CGRectGetWidth(parent.bounds), height);
        if (!CGRectEqualToRect(blur.view.frame, frame)) blur.view.frame = frame;
        if (!CGRectEqualToRect(blur.mask.frame, blur.view.bounds) || !blur.view.maskView) {
            blur.mask.frame = blur.view.bounds;
            blur.gradient.frame = blur.mask.bounds;
            blur.view.maskView = blur.mask;
        }
        if (blur.view.superview != parent) {
            [parent insertSubview:blur.view aboveSubview:listContainer];
        } else {
            NSUInteger listIdx = [parent.subviews indexOfObjectIdenticalTo:listContainer];
            NSUInteger blurIdx = [parent.subviews indexOfObjectIdenticalTo:blur.view];
            if (listIdx != NSNotFound && blurIdx != NSNotFound && blurIdx < listIdx) {
                [parent insertSubview:blur.view aboveSubview:listContainer];
            }
        }
    }];
}

#pragma mark - 快捷表情条 Cell 独立玻璃胶囊

static void applyQuickEmojiCellGlass(UICollectionViewCell *cell) {
    if (!cell || ![XHSNativeHelper supportsGlass]) return;
    if (![XHSNativeConfig.shared boolForKey:kXHSNativeGlassChat]) {
        XHSNativeChatGlassView *existing = objc_getAssociatedObject(cell, &kChatCellGlassKey);
        [existing removeFromSuperview];
        objc_setAssociatedObject(cell, &kChatCellGlassKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        return;
    }

    UIView *content = cell.contentView ?: cell;
    if (!rectIsValid(content.bounds) || CGRectGetHeight(content.bounds) < 18.0) return;

    // 清掉 Cell 与其直接容器的实色背景
    cell.backgroundColor = UIColor.clearColor;
    cell.opaque = NO;
    content.backgroundColor = UIColor.clearColor;
    content.opaque = NO;
    for (UIView *sub in content.subviews) {
        if ([sub isKindOfClass:XHSNativeChatGlassView.class]) continue;
        if ([sub isKindOfClass:UIImageView.class] || [sub isKindOfClass:UILabel.class]) continue;
        if (CGRectGetWidth(sub.bounds) >= CGRectGetWidth(content.bounds) * 0.85 &&
            colorIsVisible(sub.backgroundColor)) {
            sub.backgroundColor = UIColor.clearColor;
            sub.opaque = NO;
        }
    }

    XHSNativeChatGlassView *glass = objc_getAssociatedObject(cell, &kChatCellGlassKey);
    if (!glass) {
        glass = [[XHSNativeChatGlassView alloc] initWithFrame:content.bounds];
        objc_setAssociatedObject(cell, &kChatCellGlassKey, glass, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
    if (glass.superview != content) {
        [content insertSubview:glass atIndex:0];
    } else if (content.subviews.firstObject != glass) {
        [content insertSubview:glass atIndex:0];
    }

    CGRect target = content.bounds;
    if (!CGRectEqualToRect(glass.bounds, target)) {
        glass.bounds = target;
        glass.center = CGPointMake(CGRectGetMidX(content.bounds), CGRectGetMidY(content.bounds));
    }

    CGFloat radius = CGRectGetHeight(target) * 0.5;
    UICornerRadius *fixed = [UICornerRadius fixedRadius:radius];
    glass.cornerConfiguration = [UICornerConfiguration configurationWithUniformRadius:fixed];

    UIUserInterfaceStyle style = cell.traitCollection.userInterfaceStyle;
    UIGlassEffect *effect = [UIGlassEffect effectWithStyle:UIGlassEffectStyleClear];
    effect.interactive = YES;
    effect.tintColor = glassTintForStyle(style);
    [glass applyEffect:effect];

    attachTouchFeedback(cell, glass, NO);
}

static IMP gOrigQuickCellLayout = NULL;

static void xhs_quickEmojiCellLayout(id self, SEL _cmd) {
    if (gOrigQuickCellLayout) {
        ((void (*)(id, SEL))gOrigQuickCellLayout)(self, _cmd);
    }
    if ([self isKindOfClass:UICollectionViewCell.class]) {
        applyQuickEmojiCellGlass((UICollectionViewCell *)self);
    }
}

static void installQuickEmojiHook(void) {
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        Class cls = objc_getClass("_TtCC14XYMessageUIKit21QuickOperationBarView4Cell");
        if (!cls) return;
        Method m = class_getInstanceMethod(cls, @selector(layoutSubviews));
        if (!m) return;
        gOrigQuickCellLayout = method_getImplementation(m);
        method_setImplementation(m, (IMP)xhs_quickEmojiCellLayout);
    });
}

#pragma mark - P1 顶栏：ConversationNavigationBar 三模式布局

static UIView *findInnerTitleStack(UIView *titleView) {
    // 真机 Dump：ConversationNavigationTitleView [44,68 334x44]
    //   -> UIStackView [44,72 334x36] (满宽外框)
    //     -> UIStackView [44,72 155x36] (真正包着头像+昵称的紧凑容器)
    CGFloat outerW = CGRectGetWidth(titleView.bounds);
    if (outerW < 10.0) return nil;
    UIView *cur = titleView;
    for (int i = 0; i < 3; i++) {
        UIView *next = nil;
        for (UIView *sub in cur.subviews) {
            if (!viewIsShown(sub)) continue;
            if ([sub isKindOfClass:UIStackView.class] || [sub isKindOfClass:UIView.class]) {
                CGFloat w = CGRectGetWidth(sub.bounds);
                if (w > 20.0 && w < outerW * 0.85) {
                    return sub;
                }
                if (w >= outerW * 0.85 && CGRectGetHeight(sub.bounds) >= 24.0) {
                    next = sub;
                }
            }
        }
        if (!next) break;
        cur = next;
    }
    return nil;
}

static void resetTransformIfNeeded(UIView *view) {
    if (!view) return;
    if (!CGAffineTransformIsIdentity(view.transform)) {
        view.transform = CGAffineTransformIdentity;
    }
}

@interface XHSNativeChatAvatarProxy : UIButton
@property (nonatomic, weak) UIButton *targetButton;
- (void)proxyTapped;
@end

@implementation XHSNativeChatAvatarProxy
- (void)proxyTapped {
    UIButton *btn = self.targetButton;
    if (btn) [btn sendActionsForControlEvents:UIControlEventTouchUpInside];
}
@end

static UIButton *findFirstButtonInside(UIView *root, int depth) {
    if (!root || depth > 4) return nil;
    if ([root isKindOfClass:UIButton.class]) return (UIButton *)root;
    for (UIView *sub in root.subviews) {
        UIButton *found = findFirstButtonInside(sub, depth + 1);
        if (found) return found;
    }
    return nil;
}

static void syncAvatarProxy(UIView *bar, UIView *avatarView, CGRect visibleFrameInBar, BOOL enabled) {
    XHSNativeChatAvatarProxy *proxy = objc_getAssociatedObject(bar, &kChatAvatarProxyKey);
    if (!enabled || !avatarView || !rectIsValid(visibleFrameInBar)) {
        [proxy removeFromSuperview];
        objc_setAssociatedObject(bar, &kChatAvatarProxyKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        return;
    }
    UIButton *nativeBtn = findFirstButtonInside(avatarView, 0);
    if (!nativeBtn) return;
    if (!proxy) {
        proxy = [XHSNativeChatAvatarProxy buttonWithType:UIButtonTypeCustom];
        proxy.backgroundColor = UIColor.clearColor;
        [proxy addTarget:proxy action:@selector(proxyTapped) forControlEvents:UIControlEventTouchUpInside];
        objc_setAssociatedObject(bar, &kChatAvatarProxyKey, proxy, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
    proxy.targetButton = nativeBtn;
    proxy.frame = CGRectInset(visibleFrameInBar, -4.0, -4.0);
    if (proxy.superview != bar) {
        [bar addSubview:proxy];
    } else if (bar.subviews.lastObject != proxy) {
        [bar bringSubviewToFront:proxy];
    }
}

static void hideTopBarHairlines(UIView *view, int depth) {
    if (!view || depth > 4 || [view isKindOfClass:XHSNativeChatGlassView.class]) return;
    if (view.layer.borderWidth > 0.0 && view.layer.borderWidth <= 1.5 && CGRectGetWidth(view.bounds) >= 200.0) {
        view.layer.borderWidth = 0.0;
    }
    if (view.layer.shadowOpacity > 0.0 && CGRectGetWidth(view.bounds) >= 200.0) {
        view.layer.shadowOpacity = 0.0;
    }
    for (UIView *sub in view.subviews) {
        if ([sub isKindOfClass:XHSNativeChatGlassView.class]) continue;
        CGFloat h = CGRectGetHeight(sub.bounds);
        CGFloat w = CGRectGetWidth(sub.bounds);
        if (w >= 200.0 && h >= 0.0 && h <= 1.5 && ![sub isKindOfClass:UILabel.class]) {
            sub.hidden = YES;
            sub.backgroundColor = UIColor.clearColor;
            sub.layer.borderWidth = 0.0;
            sub.layer.shadowOpacity = 0.0;
        }
        if (depth < 4 && w >= 200.0 && h > 1.5) {
            hideTopBarHairlines(sub, depth + 1);
        }
    }
}

static void applyTextStackCentering(UIView *view, BOOL center) {
    if (!view) return;
    if ([view isKindOfClass:UIStackView.class]) {
        UIStackView *sv = (UIStackView *)view;
        if (!objc_getAssociatedObject(sv, &kChatOrigStackAlignKey)) {
            objc_setAssociatedObject(sv, &kChatOrigStackAlignKey, @(sv.alignment), OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        }
        if (sv.axis == UILayoutConstraintAxisVertical) {
            sv.alignment = center ? UIStackViewAlignmentCenter : (UIStackViewAlignment)[objc_getAssociatedObject(sv, &kChatOrigStackAlignKey) integerValue];
        }
    }
    if ([view isKindOfClass:UILabel.class]) {
        UILabel *lbl = (UILabel *)view;
        if (!objc_getAssociatedObject(lbl, &kChatOrigLabelAlignKey)) {
            objc_setAssociatedObject(lbl, &kChatOrigLabelAlignKey, @(lbl.textAlignment), OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        }
        lbl.textAlignment = center ? NSTextAlignmentCenter : (NSTextAlignment)[objc_getAssociatedObject(lbl, &kChatOrigLabelAlignKey) integerValue];
        return;
    }
    for (UIView *sub in view.subviews) {
        applyTextStackCentering(sub, center);
    }
}

static CGFloat syncConversationTopBar(UIView *bar, UIView *root, XHSNativeChatStore *store) {
    if (!bar) return 0.0;
    [store clearBacking:bar];
    hideTopBarHairlines(bar, 0);
    for (UIView *sub in bar.subviews) {
        if ([sub isKindOfClass:XHSNativeChatGlassView.class]) continue;
        if (CGRectGetWidth(sub.bounds) >= CGRectGetWidth(bar.bounds) * 0.85) {
            [store clearBacking:sub];
        }
    }

    // 1. 左右按钮（NavigationBarItemView）对称 44x44 圆形玻璃 + 按压反馈
    NSMutableArray<UIView *> *itemViews = [NSMutableArray array];
    collectDescendantsWithClassFragment(bar, @"NavigationBarItemView", itemViews, 0);
    CGFloat leftMaxX = 0.0;
    CGFloat rightMinX = CGRectGetWidth(bar.bounds);

    for (UIView *item in itemViews) {
        if (!viewIsShown(item)) continue;
        // 跳过隐藏的 floating bar 子项
        BOOL inFloating = NO;
        for (UIView *p = item.superview; p && p != bar; p = p.superview) {
            if (!viewIsShown(p)) { inFloating = YES; break; }
        }
        if (inFloating) continue;

        [store clearBacking:item];
        for (UIView *sub in item.subviews) {
            if ([classNameOf(sub) containsString:@"GlassEffect"] || [sub isKindOfClass:UIVisualEffectView.class]) {
                [store clearBacking:sub];
            }
        }

        CGRect f = [bar convertRect:item.bounds fromView:item];
        CGFloat size = 44.0;
        CGRect plate = CGRectMake(CGRectGetMidX(f) - size * 0.5,
                                  CGRectGetMidY(f) - size * 0.5,
                                  size, size);
        // 夹在 bar 边缘内，留出 8pt 边距
        if (CGRectGetMinX(plate) < 8.0) plate.origin.x = 8.0;
        if (CGRectGetMaxX(plate) > CGRectGetWidth(bar.bounds) - 8.0) {
            plate.origin.x = CGRectGetWidth(bar.bounds) - 8.0 - size;
        }
        XHSNativeChatGlassView *glass = [store placeGlassFor:item inCarrier:bar frame:plate radius:size * 0.5];
        UIView *touchTarget = item;
        for (UIView *sub in item.subviews) {
            if ([sub isKindOfClass:UIControl.class] && viewIsShown(sub)) {
                touchTarget = sub;
                break;
            }
        }
        attachTouchFeedback(touchTarget, glass, YES);

        if (CGRectGetMidX(plate) < CGRectGetMidX(bar.bounds)) {
            leftMaxX = MAX(leftMaxX, CGRectGetMaxX(plate));
        } else {
            rightMinX = MIN(rightMinX, CGRectGetMinX(plate));
        }
    }

    // 2. 顶栏标题（ConversationNavigationTitleView 内层紧凑 UIStackView）
    UIView *titleView = findDescendantWithClassFragment(bar, @"ConversationNavigationTitleView", 4);
    if (!titleView || !viewIsShown(titleView)) return 0.0;
    [store clearBacking:titleView];

    UIView *innerStack = findInnerTitleStack(titleView);
    if (!innerStack) return 0.0;

    // 找到头像容器（36x36）与文字栈（111x20）
    UIView *avatarView = nil;
    UIView *textStack = nil;
    for (UIView *sub in innerStack.subviews) {
        if (!viewIsShown(sub)) continue;
        CGFloat w = CGRectGetWidth(sub.bounds);
        CGFloat h = CGRectGetHeight(sub.bounds);
        if (!avatarView && fabs(w - h) < 6.0 && w >= 28.0 && w <= 48.0) {
            avatarView = sub;
        } else if (!textStack && w > 24.0 && h >= 14.0) {
            textStack = sub;
        }
    }

    NSInteger mode = XHSNativeConfig.shared.chatTitleStyle; // 0 靠左, 1 并排居中, 2 叠放居中
    CGFloat barMidX = CGRectGetMidX(bar.bounds);
    CGFloat safeLeft = (leftMaxX > 0.0 ? leftMaxX : 56.0) + 10.0;
    CGFloat safeRight = (rightMinX < CGRectGetWidth(bar.bounds) ? rightMinX : CGRectGetWidth(bar.bounds) - 56.0) - 10.0;

    // 先归零，测量无 transform 的真实自然位置
    resetTransformIfNeeded(innerStack);
    resetTransformIfNeeded(avatarView);
    resetTransformIfNeeded(textStack);

    CGRect naturalFrame = [bar convertRect:innerStack.bounds fromView:innerStack];
    if (!rectIsValid(naturalFrame)) return 0.0;

    if (mode == 0) {
        // 默认靠左：仅保证和左侧返回按钮圆圈留足间距，收紧胶囊宽度
        CGFloat tx = 0.0;
        if (CGRectGetMinX(naturalFrame) - 8.0 < safeLeft) {
            tx = safeLeft - (CGRectGetMinX(naturalFrame) - 8.0);
        }
        if (fabs(tx) > 0.5) {
            innerStack.transform = CGAffineTransformMakeTranslation(tx, 0.0);
        }
        CGRect placed = CGRectOffset(naturalFrame, tx, 0.0);
        CGRect plate = CGRectInset(placed, -8.0, -5.0);
        if (CGRectGetMaxX(plate) > safeRight) {
            plate.size.width = MAX(60.0, safeRight - CGRectGetMinX(plate));
        }
        CGFloat radius = CGRectGetHeight(plate) * 0.5;
        XHSNativeChatGlassView *glass = [store placeGlassFor:innerStack inCarrier:bar frame:plate radius:radius];
        attachTouchFeedback(innerStack, glass, NO);
        applyTextStackCentering(textStack, NO);
        syncAvatarProxy(bar, nil, CGRectZero, NO);
    } else if (mode == 1) {
        // 并排紧凑居中：整体水平移至屏幕正中，夹在左右圆圈之间
        CGFloat tx = barMidX - CGRectGetMidX(naturalFrame);
        CGFloat minX = CGRectGetMinX(naturalFrame) + tx - 10.0;
        CGFloat maxX = CGRectGetMaxX(naturalFrame) + tx + 10.0;
        if (minX < safeLeft) tx += (safeLeft - minX);
        if (maxX > safeRight) tx -= (maxX - safeRight);
        innerStack.transform = CGAffineTransformMakeTranslation(tx, 0.0);

        CGRect placed = CGRectOffset(naturalFrame, tx, 0.0);
        CGRect plate = CGRectInset(placed, -10.0, -5.0);
        CGFloat radius = CGRectGetHeight(plate) * 0.5;
        XHSNativeChatGlassView *glass = [store placeGlassFor:innerStack inCarrier:bar frame:plate radius:radius];
        attachTouchFeedback(innerStack, glass, NO);
        applyTextStackCentering(textStack, NO);
        syncAvatarProxy(bar, nil, CGRectZero, NO);
    } else if (avatarView && textStack) {
        // 叠放居中（DYKiller / iMessage 风格）：大头像主角在上居中，可读昵称胶囊紧贴在下
        bar.clipsToBounds = NO;
        titleView.clipsToBounds = NO;
        innerStack.clipsToBounds = NO;

        CGRect avNat = [bar convertRect:avatarView.bounds fromView:avatarView];
        CGRect txNat = [bar convertRect:textStack.bounds fromView:textStack];
        CGFloat barMidY = CGRectGetMidY(bar.bounds);

        CGFloat avScale = 1.20;
        CGFloat avDx = barMidX - CGRectGetMidX(avNat);
        CGFloat avDy = (barMidY - 14.0) - CGRectGetMidY(avNat);
        avatarView.transform = CGAffineTransformConcat(
            CGAffineTransformMakeScale(avScale, avScale),
            CGAffineTransformMakeTranslation(avDx, avDy)
        );

        applyTextStackCentering(textStack, YES);

        CGFloat txScale = 0.96;
        CGFloat pillH = MAX(26.0, CGRectGetHeight(txNat) * txScale + 10.0);
        CGFloat pillCenterY = barMidY + 18.0 + MAX(0.0, (pillH - 26.0) * 0.35);

        CGFloat txDx = barMidX - CGRectGetMidX(txNat);
        CGFloat txDy = pillCenterY - CGRectGetMidY(txNat);
        textStack.transform = CGAffineTransformConcat(
            CGAffineTransformMakeScale(txScale, txScale),
            CGAffineTransformMakeTranslation(txDx, txDy)
        );

        CGFloat pillW = MIN(MAX(CGRectGetWidth(txNat) * txScale + 22.0, 80.0), safeRight - safeLeft);
        CGRect plate = CGRectMake(barMidX - pillW * 0.5,
                                  pillCenterY - pillH * 0.5,
                                  pillW, pillH);
        XHSNativeChatGlassView *glass = [store placeGlassFor:innerStack inCarrier:bar frame:plate radius:MIN(pillH * 0.5, 22.0)];
        attachTouchFeedback(textStack, glass, NO);

        CGFloat avSizeW = CGRectGetWidth(avNat) * avScale;
        CGFloat avSizeH = CGRectGetHeight(avNat) * avScale;
        CGRect visibleAvFrame = CGRectMake(barMidX - avSizeW * 0.5,
                                           (barMidY - 14.0) - avSizeH * 0.5,
                                           avSizeW, avSizeH);
        syncAvatarProxy(bar, avatarView, visibleAvFrame, YES);

        if (root) {
            return [bar convertPoint:CGPointMake(0.0, CGRectGetMaxY(plate)) toView:root].y;
        }
    }
    (void)kChatOrigTransformKey;
    return 0.0;
}

#pragma mark - P1 底部快捷表情条 & 输入栏

static void syncQuickOperationBar(UIView *quickBar, XHSNativeChatStore *store) {
    if (!quickBar || !viewIsShown(quickBar)) return;
    [store clearBacking:quickBar];
    for (UIView *sub in quickBar.subviews) {
        if ([sub isKindOfClass:UICollectionView.class]) {
            [store clearBacking:sub];
            UICollectionView *cv = (UICollectionView *)sub;
            for (UICollectionViewCell *cell in cv.visibleCells) {
                applyQuickEmojiCellGlass(cell);
            }
        } else if (CGRectGetWidth(sub.bounds) >= CGRectGetWidth(quickBar.bounds) * 0.85) {
            [store clearBacking:sub];
            for (UIView *inner in sub.subviews) {
                if ([inner isKindOfClass:UICollectionView.class]) {
                    [store clearBacking:inner];
                    UICollectionView *cv = (UICollectionView *)inner;
                    for (UICollectionViewCell *cell in cv.visibleCells) {
                        applyQuickEmojiCellGlass(cell);
                    }
                }
            }
        }
    }
}

static BOOL syncShortcutInputBar(UIView *barRoot, XHSNativeChatStore *store) {
    if (!barRoot || !viewIsShown(barRoot)) return NO;

    UIView *content = findDescendantWithClassFragment(barRoot, @"XYPMMessageShortcutBarBaseContentView", 3) ?: barRoot;
    NSMutableArray<UIView *> *probeIcons = [NSMutableArray array];
    collectDescendantsWithClassFragment(content, @"XYPMMessageShortcutBarIconView", probeIcons, 4);
    UIView *probeText = findDescendantWithClassFragment(content, @"XYPMMessageShortcutBarTextContainerView", 4);
    if (probeIcons.count == 0 && !probeText) return NO;

    [store clearBacking:barRoot];

    [store clearBacking:content];

    // 清理同级实色底板
    UIView *parent = barRoot.superview;
    if (parent && ![classNameOf(parent) containsString:@"EmojiBackground"]) {
        if (CGRectGetHeight(parent.bounds) < 180.0 && CGRectGetWidth(parent.bounds) >= CGRectGetWidth(barRoot.bounds) * 0.9) {
            [store clearBacking:parent];
        }
    }

    // 1. 三个图标（语音 / 表情 / +）：外包对称 40x40 圆形 Clear 玻璃
    NSMutableArray<UIView *> *iconViews = [NSMutableArray array];
    collectDescendantsWithClassFragment(content, @"XYPMMessageShortcutBarIconView", iconViews, 4);
    for (UIView *icon in iconViews) {
        if (!viewIsShown(icon)) continue;
        [store clearBacking:icon];
        if (icon.superview && icon.superview != content && CGRectGetWidth(icon.superview.bounds) <= 50.0) {
            [store clearBacking:icon.superview];
        }
        CGRect f = [content convertRect:icon.bounds fromView:icon];
        CGFloat size = 34.0;
        CGRect plate = CGRectMake(CGRectGetMidX(f) - size * 0.5,
                                  CGRectGetMidY(f) - size * 0.5,
                                  size, size);
        XHSNativeChatGlassView *glass = [store placeGlassFor:icon inCarrier:content frame:plate radius:size * 0.5];
        attachTouchFeedback(icon.superview && CGRectGetWidth(icon.superview.bounds) <= 50.0 ? icon.superview : icon,
                            glass, YES);
    }

    // 2. 中间输入框容器：Clear 胶囊玻璃
    UIView *textContainer = findDescendantWithClassFragment(content, @"XYPMMessageShortcutBarTextContainerView", 4);
    if (textContainer && viewIsShown(textContainer)) {
        [store clearBacking:textContainer];
        if (textContainer.superview && textContainer.superview != content &&
            CGRectGetWidth(textContainer.superview.bounds) < CGRectGetWidth(content.bounds) * 0.9) {
            [store clearBacking:textContainer.superview];
        }
        for (UIView *sub in textContainer.subviews) {
            if ([sub isKindOfClass:UITextView.class] || [classNameOf(sub) containsString:@"SendTextView"]) {
                [store clearBacking:sub];
            }
        }
        CGRect f = [content convertRect:textContainer.bounds fromView:textContainer];
        CGFloat radius = MIN(CGRectGetHeight(f), 44.0) * 0.5;
        XHSNativeChatGlassView *glass = [store placeGlassFor:textContainer inCarrier:content frame:CGRectInset(f, 1.0, -1.0) radius:radius];
        attachTouchFeedback(textContainer, glass, NO);
    }
    return YES;
}

#pragma mark - P1 背景固态清理 + 列表全屏穿透

static void clearEmojiPreviewBottomBlocker(UIView *root, XHSNativeChatStore *store) {
    UIView *preview = findDescendantWithClassFragment(root, @"EmojiBackgroundPreviewView", 3);
    if (!preview) return;
    CGFloat previewH = CGRectGetHeight(preview.bounds);
    CGFloat previewW = CGRectGetWidth(preview.bounds);
    for (UIView *sub in preview.subviews) {
        if (!viewIsShown(sub)) continue;
        CGRect f = sub.frame;
        // 真机 Dump：UIView [0,824 440x132] bg=rgba(0.10,0.08,0.08,1.00)
        if (CGRectGetMinY(f) >= previewH * 0.62 &&
            CGRectGetWidth(f) >= previewW * 0.9 &&
            CGRectGetHeight(f) >= 44.0 &&
            colorIsVisible(sub.backgroundColor)) {
            [store clearBacking:sub];
        }
    }
}

static void extendChatTableViewIfNeeded(UITableView *table, UIView *root,
                                        CGFloat topBarBottom, CGFloat bottomChromeTop) {
    if (!table || !root || !table.superview) return;
    CGFloat rootW = CGRectGetWidth(root.bounds);
    CGFloat rootH = CGRectGetHeight(root.bounds);
    if (rootW < 280.0 || rootH < 480.0) return;

    // 仅在消息列表确实处于「被裁短」状态，或已被我们拉满时维护 inset
    CGRect targetInRoot = CGRectMake(0.0, 0.0, rootW, rootH);
    CGRect targetInSuper = [table.superview convertRect:targetInRoot fromView:root];

    if (!objc_getAssociatedObject(table, &kChatInsetSavedKey)) {
        objc_setAssociatedObject(table, &kChatInsetSavedKey, @YES, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        objc_setAssociatedObject(table, &kChatOrigTopInsetKey, @(table.contentInset.top), OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        objc_setAssociatedObject(table, &kChatOrigBottomInsetKey, @(table.contentInset.bottom), OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }

    CGFloat desiredTop = MAX(0.0, topBarBottom);
    CGFloat desiredBottom = (bottomChromeTop > 0.0 && bottomChromeTop < rootH)
                            ? (rootH - bottomChromeTop + 8.0)
                            : MAX(root.safeAreaInsets.bottom, 34.0) + 100.0;

    // 检查是否本来就在最底部，避免拉满后跳滚动条
    CGFloat maxOffsetBefore = MAX(0.0, table.contentSize.height + table.adjustedContentInset.bottom - CGRectGetHeight(table.bounds));
    BOOL nearBottom = (table.contentOffset.y >= maxOffsetBefore - 40.0);

    BOOL frameChanged = fabs(table.frame.origin.y - targetInSuper.origin.y) > 1.0 ||
                        fabs(table.frame.size.height - targetInSuper.size.height) > 1.0;

    UIEdgeInsets inset = table.contentInset;
    BOOL insetChanged = fabs(inset.top - desiredTop) > 1.0 || fabs(inset.bottom - desiredBottom) > 1.0;

    if (frameChanged || insetChanged) {
        [UIView performWithoutAnimation:^{
            if (frameChanged) {
                table.frame = targetInSuper;
            }
            if (insetChanged) {
                UIEdgeInsets nextInset = inset;
                nextInset.top = desiredTop;
                nextInset.bottom = desiredBottom;
                table.contentInset = nextInset;
                UIEdgeInsets scrollInd = table.verticalScrollIndicatorInsets;
                scrollInd.top = desiredTop;
                scrollInd.bottom = desiredBottom;
                table.verticalScrollIndicatorInsets = scrollInd;
            }
            if (nearBottom) {
                CGFloat maxOffsetAfter = MAX(-table.adjustedContentInset.top,
                                             table.contentSize.height + table.adjustedContentInset.bottom - CGRectGetHeight(table.bounds));
                if (table.contentOffset.y < maxOffsetAfter) {
                    table.contentOffset = CGPointMake(table.contentOffset.x, maxOffsetAfter);
                }
            }
        }];
    }
}

static UIView *directChildContaining(UIView *view, UIView *root) {
    if (!view || !root) return nil;
    UIView *cur = view;
    while (cur && cur.superview && cur.superview != root) {
        cur = cur.superview;
    }
    return (cur && cur.superview == root) ? cur : nil;
}

static void enforceChatZOrder(UIView *root, UIView *preview, UIView *table,
                              UIView *blurView, UIView *pinView, UIView *topBar,
                              UIView *quickBar, UIView *inputBar) {
    if (!root) return;
    UIView *previewChild = directChildContaining(preview, root);
    UIView *listChild = directChildContaining(table, root);
    UIView *pinChild = directChildContaining(pinView, root);
    UIView *topChild = directChildContaining(topBar, root);
    UIView *quickChild = directChildContaining(quickBar, root);
    UIView *inputChild = directChildContaining(inputBar, root);

    [UIView performWithoutAnimation:^{
        if (previewChild && root.subviews.firstObject != previewChild) {
            [root sendSubviewToBack:previewChild];
        }
        if (listChild && previewChild && listChild != previewChild) {
            NSUInteger pIdx = [root.subviews indexOfObjectIdenticalTo:previewChild];
            NSUInteger lIdx = [root.subviews indexOfObjectIdenticalTo:listChild];
            if (pIdx != NSNotFound && lIdx != NSNotFound && lIdx < pIdx) {
                [root insertSubview:listChild aboveSubview:previewChild];
            }
        }
        if (blurView && listChild && blurView != listChild && blurView.superview == root) {
            NSUInteger lIdx = [root.subviews indexOfObjectIdenticalTo:listChild];
            NSUInteger bIdx = [root.subviews indexOfObjectIdenticalTo:blurView];
            if (lIdx != NSNotFound && bIdx != NSNotFound && bIdx < lIdx) {
                [root insertSubview:blurView aboveSubview:listChild];
            }
        }
        NSMutableArray<UIView *> *chromes = [NSMutableArray array];
        if (pinChild && pinChild != listChild && pinChild != topChild) [chromes addObject:pinChild];
        if (topChild && topChild != listChild && ![chromes containsObject:topChild]) [chromes addObject:topChild];
        if (quickChild && quickChild != listChild && ![chromes containsObject:quickChild]) [chromes addObject:quickChild];
        if (inputChild && inputChild != listChild && ![chromes containsObject:inputChild]) [chromes addObject:inputChild];

        NSUInteger floorIdx = 0;
        if (listChild) {
            NSUInteger lIdx = [root.subviews indexOfObjectIdenticalTo:listChild];
            if (lIdx != NSNotFound) floorIdx = MAX(floorIdx, lIdx);
        }
        if (blurView && blurView.superview == root) {
            NSUInteger bIdx = [root.subviews indexOfObjectIdenticalTo:blurView];
            if (bIdx != NSNotFound) floorIdx = MAX(floorIdx, bIdx);
        }
        for (UIView *chrome in chromes) {
            NSUInteger cIdx = [root.subviews indexOfObjectIdenticalTo:chrome];
            if (cIdx != NSNotFound && cIdx < floorIdx) {
                [root bringSubviewToFront:chrome];
            }
        }
        // 确保置顶文件条在顶栏下面
        if (pinChild && topChild && pinChild != topChild) {
            NSUInteger pIdx = [root.subviews indexOfObjectIdenticalTo:pinChild];
            NSUInteger tIdx = [root.subviews indexOfObjectIdenticalTo:topChild];
            if (pIdx != NSNotFound && tIdx != NSNotFound && tIdx < pIdx) {
                [root bringSubviewToFront:topChild];
            }
        }
    }];
}

#pragma mark - iOS 26 全局右滑返回（可选开关，默认关）

@interface XHSNativeChatPopState : NSObject <UIGestureRecognizerDelegate>
@property (nonatomic, weak) UIGestureRecognizer *gesture;
@property (nonatomic, weak) id<UIGestureRecognizerDelegate> savedDelegate;
@property (nonatomic, assign) BOOL savedEnabled;
@property (nonatomic, weak) UIView *chatRoot;
@property (nonatomic, weak) UINavigationController *nav;
@end

@implementation XHSNativeChatPopState
- (BOOL)gestureRecognizerShouldBegin:(UIGestureRecognizer *)gestureRecognizer {
    UINavigationController *nav = self.nav;
    if (!nav || nav.viewControllers.count <= 1) return NO;
    UIView *root = self.chatRoot;
    if (root) {
        UIView *quickBar = findDescendantWithClassFragment(root, @"QuickOperationBarView", 4);
        if (quickBar && viewIsShown(quickBar)) {
            CGPoint pt = [gestureRecognizer locationInView:quickBar];
            if (CGRectContainsPoint(quickBar.bounds, pt)) return NO;
        }
    }
    return YES;
}
- (BOOL)gestureRecognizer:(UIGestureRecognizer *)gestureRecognizer
shouldRecognizeSimultaneouslyWithGestureRecognizer:(UIGestureRecognizer *)otherGestureRecognizer {
    return NO;
}
@end

static void syncContentPopGesture(UIViewController *controller) {
    UINavigationController *nav = controller.navigationController;
    SEL sel = NSSelectorFromString(@"interactiveContentPopGestureRecognizer");
    if (!nav || ![nav respondsToSelector:sel]) return;
    UIGestureRecognizer *pop = ((UIGestureRecognizer *(*)(id, SEL))objc_msgSend)(nav, sel);
    if (![pop isKindOfClass:UIGestureRecognizer.class]) return;

    BOOL wanted = [XHSNativeConfig.shared isOn:kXHSNativeChatContentPop];
    XHSNativeChatPopState *state = objc_getAssociatedObject(controller, &kChatPopStateKey);
    if (wanted) {
        if (!state) {
            state = [XHSNativeChatPopState new];
            state.gesture = pop;
            state.savedDelegate = pop.delegate;
            state.savedEnabled = pop.enabled;
            objc_setAssociatedObject(controller, &kChatPopStateKey, state, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        }
        state.chatRoot = controller.view;
        state.nav = nav;
        pop.enabled = YES;
        pop.delegate = state;
    } else if (state && state.gesture == pop) {
        pop.enabled = state.savedEnabled;
        pop.delegate = state.savedDelegate;
        objc_setAssociatedObject(controller, &kChatPopStateKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
}

#pragma mark - 持久层级守卫与键盘重绘

@interface XHSNativeChatLayoutRefs : NSObject
@property (nonatomic, weak) UIViewController *controller;
@property (nonatomic, weak) UIView *root;
@property (nonatomic, weak) UIView *preview;
@property (nonatomic, weak) UIView *table;
@property (nonatomic, weak) UIView *blurView;
@property (nonatomic, weak) UIView *topBar;
@property (nonatomic, weak) UIView *quickBar;
@property (nonatomic, weak) UIView *inputBar;
@end

@implementation XHSNativeChatLayoutRefs
@end

static void enforceChatZOrder(UIView *root, UIView *preview, UIView *table,
                              UIView *blurView, UIView *pinView, UIView *topBar,
                              UIView *quickBar, UIView *inputBar);

// v5.3: 已移除全局 UITableView -layoutSubviews hook，杜绝无限 layoutSubviews 死循环

@interface XHSNativeChatKeyboardObserver : NSObject
@property (nonatomic, weak) UIViewController *controller;
- (void)keyboardChanged:(NSNotification *)note;
@end

@implementation XHSNativeChatKeyboardObserver
- (void)keyboardChanged:(NSNotification *)note {
    __weak UIViewController *vc = self.controller;
    dispatch_async(dispatch_get_main_queue(), ^{
        if (vc && vc.isViewLoaded && vc.view.window) {
            [XHSNativeChatGlass syncChatController:vc];
        }
    });
}
- (void)dealloc {
    [NSNotificationCenter.defaultCenter removeObserver:self];
}
@end

static void installKeyboardObserver(UIViewController *controller) {
    if (!controller || objc_getAssociatedObject(controller, &kChatKeyboardObsKey)) return;
    XHSNativeChatKeyboardObserver *obs = [XHSNativeChatKeyboardObserver new];
    obs.controller = controller;
    NSNotificationCenter *nc = NSNotificationCenter.defaultCenter;
    [nc addObserver:obs selector:@selector(keyboardChanged:) name:UIKeyboardDidShowNotification object:nil];
    [nc addObserver:obs selector:@selector(keyboardChanged:) name:UIKeyboardWillHideNotification object:nil];
    [nc addObserver:obs selector:@selector(keyboardChanged:) name:UIKeyboardDidHideNotification object:nil];
    objc_setAssociatedObject(controller, &kChatKeyboardObsKey, obs, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
}

#pragma mark - 公开入口

@implementation XHSNativeChatGlass

+ (void)installHooksIfNeeded {
    installQuickEmojiHook();
}

static UIView *findGroupPinnedBar(UIView *root, UIView **outContainer) {
    UIView *container = findDescendantWithClassFragment(root, @"ChatPinContainerView", 3);
    if (!container) return nil;
    if (outContainer) *outContainer = container;
    hideTopBarHairlines(container, 0);
    UIView *bar = findDescendantWithClassFragment(container, @"BarView", 3);
    if (bar && viewIsShown(bar) && CGRectGetHeight(bar.bounds) >= 36.0 && CGRectGetHeight(bar.bounds) <= 80.0) {
        return bar;
    }
    return nil;
}

static void syncGroupPinnedBar(UIView *pinBar, UIView *root, CGFloat pillBottomInRoot, XHSNativeChatStore *store) {
    if (!pinBar || !root) return;
    resetTransformIfNeeded(pinBar);
    CGFloat desiredTop = (pillBottomInRoot > 0.0) ? (pillBottomInRoot + 6.0) : 0.0;
    if (XHSNativeConfig.shared.chatTitleStyle == 2 && desiredTop > 0.0) {
        CGFloat naturalTop = [pinBar convertPoint:CGPointZero toView:root].y;
        if (naturalTop < desiredTop - 0.5) {
            pinBar.transform = CGAffineTransformMakeTranslation(0.0, desiredTop - naturalTop);
        }
    }
    // 把置顶条本身的白底替换成通透玻璃胶囊
    [store clearBacking:pinBar];
    for (UIView *sub in pinBar.subviews) {
        if ([sub isKindOfClass:XHSNativeChatGlassView.class]) continue;
        if (CGRectGetWidth(sub.bounds) >= CGRectGetWidth(pinBar.bounds) * 0.85 &&
            CGRectGetHeight(sub.bounds) >= 36.0) {
            [store clearBacking:sub];
            CGRect f = sub.bounds;
            CGFloat radius = MIN(CGRectGetHeight(f) * 0.5, 22.0);
            [store placeGlassFor:sub inCarrier:sub frame:f radius:radius];
        }
    }
}

static UIView *findGroupBottomShortcutBar(UIView *root, UIView *inputBar, UIView *quickBar,
                                          UIView *topBar, UIView *pinContainer, UIView *table, UIView *preview) {
    if (!root || !inputBar || !viewIsShown(inputBar)) return nil;
    if (quickBar && viewIsShown(quickBar)) return nil;
    CGRect inputFrame = [root convertRect:inputBar.bounds fromView:inputBar];
    CGFloat inputTop = CGRectGetMinY(inputFrame);
    UIView *inputDirect = directChildContaining(inputBar, root);
    UIView *listDirect = directChildContaining(table, root);
    UIView *previewDirect = directChildContaining(preview, root);
    UIView *pinDirect = directChildContaining(pinContainer, root);
    UIView *topDirect = directChildContaining(topBar, root);

    NSMutableArray<UIView *> *candidates = [NSMutableArray array];
    for (UIView *sub in root.subviews) {
        if (!viewIsShown(sub) || [sub isKindOfClass:XHSNativeChatGlassView.class]) continue;
        if (sub == listDirect || sub == previewDirect || sub == pinDirect || sub == topDirect) continue;
        if (sub == inputDirect) {
            // 也检查 inputDirect 内部紧贴 inputBar 上方的条
            for (UIView *inner in sub.subviews) {
                if (!viewIsShown(inner) || inner == inputBar || [inner isKindOfClass:XHSNativeChatGlassView.class]) continue;
                CGRect f = [root convertRect:inner.bounds fromView:inner];
                CGFloat h = CGRectGetHeight(f);
                if (h >= 28.0 && h <= 60.0 && CGRectGetWidth(f) >= 60.0 &&
                    CGRectGetMaxY(f) >= inputTop - 16.0 && CGRectGetMaxY(f) <= inputTop + 8.0) {
                    [candidates addObject:inner];
                }
            }
            continue;
        }
        CGRect f = [root convertRect:sub.bounds fromView:sub];
        CGFloat h = CGRectGetHeight(f);
        if (h >= 28.0 && h <= 60.0 && CGRectGetWidth(f) >= 60.0 &&
            CGRectGetMaxY(f) >= inputTop - 16.0 && CGRectGetMaxY(f) <= inputTop + 8.0) {
            [candidates addObject:sub];
        }
    }
    return candidates.firstObject;
}

static void syncGroupBottomShortcutBar(UIView *shortcutBar, XHSNativeChatStore *store) {
    if (!shortcutBar || !viewIsShown(shortcutBar)) return;
    [store clearBacking:shortcutBar];
    // 清掉实色卡片并铺 Clear 玻璃胶囊（若整条宽则包内层小胶囊）
    BOOL styledInner = NO;
    for (UIView *sub in shortcutBar.subviews) {
        if ([sub isKindOfClass:XHSNativeChatGlassView.class] || !viewIsShown(sub)) continue;
        CGFloat h = CGRectGetHeight(sub.bounds);
        CGFloat w = CGRectGetWidth(sub.bounds);
        if (h >= 24.0 && h <= 46.0 && w >= 50.0 && w < CGRectGetWidth(shortcutBar.bounds) * 0.85 &&
            colorIsVisible(sub.backgroundColor)) {
            [store clearBacking:sub];
            CGFloat radius = MIN(h * 0.5, 18.0);
            [store placeGlassFor:sub inCarrier:sub frame:sub.bounds radius:radius];
            styledInner = YES;
        }
    }
    if (!styledInner) {
        CGRect f = shortcutBar.bounds;
        CGFloat radius = MIN(CGRectGetHeight(f) * 0.5, 18.0);
        [store placeGlassFor:shortcutBar inCarrier:shortcutBar frame:f radius:radius];
    }
}

+ (void)syncChatController:(UIViewController *)controller {
    installQuickEmojiHook();
    if (!controller.isViewLoaded || !controller.view.window) return;
    syncContentPopGesture(controller);
    if (![XHSNativeHelper supportsGlass]) return;
    installKeyboardObserver(controller);

    BOOL enabled = [XHSNativeConfig.shared boolForKey:kXHSNativeGlassChat];
    if (!enabled) {
        syncTopBlur(controller, nil, nil, nil, UIUserInterfaceStyleUnspecified, 0.0, NO);
        [XHSNativeChatStore removeStoreForOwner:controller key:&kChatStoreKey];
        [XHSNativeChatStore removeStoreForOwner:controller key:&kInputStoreKey];
        return;
    }

    UIView *root = controller.view;
    UIUserInterfaceStyle style = root.traitCollection.userInterfaceStyle;
    XHSNativeChatStore *store = [XHSNativeChatStore storeForOwner:controller create:YES];
    [store beginWithStyle:style];

    // 1. 清理 EmojiBackgroundPreviewView 底部固态遮挡
    clearEmojiPreviewBottomBlocker(root, store);

    // 2. 定位顶栏、置顶文件条、快捷表情条、群聊底部快捷条、输入条、聊天列表
    UIView *preview = findDescendantWithClassFragment(root, @"EmojiBackgroundPreviewView", 3);
    UIView *topBar = findDescendantWithClassFragment(root, @"ConversationNavigationBar", 3);
    UIView *pinContainer = nil;
    UIView *pinBar = findGroupPinnedBar(root, &pinContainer);
    UIView *quickBar = findDescendantWithClassFragment(root, @"QuickOperationBarView", 4);
    UIView *inputBar = findDescendantWithClassFragment(root, @"XYPMMessageShortcutBarBaseView", 5);
    UITableView *table = nil;
    findPrimaryTableView(root, root, &table, 0);
    UIView *groupShortcutBar = findGroupBottomShortcutBar(root, inputBar, quickBar, topBar, pinContainer, table, preview);

    // 3. 顶栏三模式布局 + 独立 Clear 玻璃（先算好叠放胶囊底边，供置顶文件条避让）
    CGFloat pillBottomInRoot = 0.0;
    if (topBar) {
        pillBottomInRoot = syncConversationTopBar(topBar, root, store);
    }

    // 4. 群聊置顶文件条避让 + 玻璃化
    if (pinBar) {
        syncGroupPinnedBar(pinBar, root, pillBottomInRoot, store);
    }

    // 5. 列表全屏穿透（让聊天消息和表情背景真正滑过顶栏与底栏玻璃下方）
    CGFloat topBarBottom = topBar ? [topBar convertPoint:CGPointMake(0.0, CGRectGetMaxY(topBar.bounds)) toView:root].y
                                  : root.safeAreaInsets.top + 56.0;
    if (pillBottomInRoot > topBarBottom) topBarBottom = pillBottomInRoot;
    CGFloat bottomChromeTop = 0.0;
    if (quickBar && viewIsShown(quickBar)) {
        bottomChromeTop = [quickBar convertPoint:CGPointZero toView:root].y;
    } else if (groupShortcutBar && viewIsShown(groupShortcutBar)) {
        bottomChromeTop = [groupShortcutBar convertPoint:CGPointZero toView:root].y;
    } else if (inputBar && viewIsShown(inputBar)) {
        bottomChromeTop = [inputBar convertPoint:CGPointZero toView:root].y;
    }
    if (table) {
        extendChatTableViewIfNeeded(table, root, topBarBottom, bottomChromeTop);
    }

    // 6. 顶部渐进模糊（拉长柔和羽化到 +44pt，消除浅色背景上的横边）
    CGFloat chatBlurBottom = topBarBottom + 44.0;
    syncTopBlur(controller, root, topBar, table, style, chatBlurBottom, (topBar != nil && table != nil));

    // 7. 快捷表情条 / 群聊底部「# 体验建议」快捷条独立 Clear 玻璃胶囊
    if (quickBar) {
        syncQuickOperationBar(quickBar, store);
    }
    if (groupShortcutBar) {
        syncGroupBottomShortcutBar(groupShortcutBar, store);
    }

    // 8. 输入栏使用独立仓库，避免键盘动画空遍历把旧玻璃误删
    if (inputBar) {
        XHSNativeChatStore *inputStore = [XHSNativeChatStore storeForOwner:controller key:&kInputStoreKey create:YES];
        [inputStore beginWithStyle:style];
        BOOL synced = syncShortcutInputBar(inputBar, inputStore);
        if (synced) {
            [inputStore end];
        } else {
            [CATransaction commit];
        }
    }

    // 9. 严格幂等重排层级：背景 -> 列表 -> 顶部模糊 -> 置顶文件条 -> 顶栏 / 快捷条 / 输入栏置顶
    XHSNativeChatTopBlur *blurObj = objc_getAssociatedObject(controller, &kChatTopBlurKey);
    enforceChatZOrder(root, preview, table, blurObj ? blurObj.view : nil, pinContainer, topBar, quickBar ?: groupShortcutBar, inputBar);


    [store end];
}

+ (void)syncInputBarController:(UIViewController *)controller {
    installQuickEmojiHook();
    if (![XHSNativeHelper supportsGlass] || !controller.isViewLoaded || !controller.view.window) return;

    BOOL enabled = [XHSNativeConfig.shared boolForKey:kXHSNativeGlassChat];
    if (!enabled) {
        [XHSNativeChatStore removeStoreForOwner:controller key:&kInputStoreKey];
        return;
    }

    UIView *root = controller.view;
    if (!viewIsShown(root)) return;

    UIUserInterfaceStyle style = root.traitCollection.userInterfaceStyle;
    XHSNativeChatStore *store = [XHSNativeChatStore storeForOwner:controller key:&kInputStoreKey create:YES];
    [store beginWithStyle:style];

    UIView *quickBar = findDescendantWithClassFragment(root, @"QuickOperationBarView", 4);
    if (quickBar) syncQuickOperationBar(quickBar, store);

    UIView *inputBar = findDescendantWithClassFragment(root, @"XYPMMessageShortcutBarBaseView", 4) ?: root;
    BOOL synced = syncShortcutInputBar(inputBar, store);
    if (synced) {
        [store end];
    } else {
        [CATransaction commit];
    }
}

+ (void)syncMessageCenterController:(UIViewController *)controller {
    if (![XHSNativeHelper supportsGlass] || !controller.isViewLoaded || !controller.view.window) return;

    BOOL enabled = [XHSNativeConfig.shared boolForKey:kXHSNativeGlassMessages];
    if (!enabled) {
        syncTopBlur(controller, nil, nil, nil, UIUserInterfaceStyleUnspecified, 0.0, NO);
        [XHSNativeChatStore removeStoreForOwner:controller];
        return;
    }

    // P2 真机 Dump：bounds=440x840, navBar frame=[0,-54 440x54]，说明未延伸到导航栏下方
    controller.edgesForExtendedLayout |= UIRectEdgeTop;
    controller.extendedLayoutIncludesOpaqueBars = YES;

    UINavigationBar *navBar = controller.navigationController.navigationBar;
    UIView *root = controller.view;
    UIUserInterfaceStyle style = root.traitCollection.userInterfaceStyle;
    XHSNativeChatStore *store = [XHSNativeChatStore storeForOwner:controller create:YES];
    [store beginWithStyle:style];

    if (navBar && !controller.navigationController.navigationBarHidden) {
        UINavigationBarAppearance *appearance = [[UINavigationBarAppearance alloc] init];
        [appearance configureWithTransparentBackground];
        appearance.backgroundColor = UIColor.clearColor;
        appearance.shadowColor = UIColor.clearColor;
        appearance.backgroundImage = [UIImage new];
        appearance.shadowImage = [UIImage new];
        navBar.standardAppearance = appearance;
        navBar.scrollEdgeAppearance = appearance;
        navBar.compactAppearance = appearance;
        navBar.translucent = YES;
        navBar.backgroundColor = UIColor.clearColor;
        for (UIView *sub in navBar.subviews) {
            if ([classNameOf(sub) containsString:@"BarBackground"]) {
                [store clearBacking:sub];
                for (UIView *inner in sub.subviews) {
                    if ([inner isKindOfClass:UIVisualEffectView.class] || colorIsVisible(inner.backgroundColor)) {
                        [store clearBacking:inner];
                    }
                }
            }
        }
    }

    UITableView *table = nil;
    findPrimaryTableView(root, root, &table, 0);
    CGFloat blurBottom = 0.0;
    if (navBar && !controller.navigationController.navigationBarHidden) {
        blurBottom = [navBar convertPoint:CGPointMake(0.0, CGRectGetMaxY(navBar.bounds)) toView:root].y;
    }
    if (blurBottom < root.safeAreaInsets.top + 44.0) {
        blurBottom = root.safeAreaInsets.top + 54.0;
    }

    syncTopBlur(controller, root, navBar, table, style, blurBottom, (table != nil));
    [store end];
}

@end
