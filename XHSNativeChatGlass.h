//
//  XHSNativeChatGlass.h
//  XHSNative
//
//  v5：基于真机视图树精准适配 XYPMChatViewController (P1) 与 XYPMMessageCenterViewController (P2)，
//  参考 DYKiller (MIT License) 的 iMessage 风格液态玻璃思路，不依赖 GlassForSlabs / MMKV / 官方 AB 开关。
//
#import <UIKit/UIKit.h>

@interface XHSNativeChatGlass : NSObject

+ (void)installHooksIfNeeded;
+ (void)syncChatController:(UIViewController *)controller;
+ (void)syncInputBarController:(UIViewController *)controller;
+ (void)syncMessageCenterController:(UIViewController *)controller;

@end
