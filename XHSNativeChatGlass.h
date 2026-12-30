//
//  XHSNativeChatGlass.h
//  XHSNative
//
//  参考 DYKiller (MIT License) 的 iMessage 风格液态玻璃思路，
//  不依赖 GlassForSlabs / MMKV / 官方 AB 开关。
//
#import <UIKit/UIKit.h>

@interface XHSNativeChatGlass : NSObject

+ (void)syncChatController:(UIViewController *)controller;
+ (void)syncInputBarController:(UIViewController *)controller;
+ (void)installExporterOnController:(UIViewController *)controller;

@end
