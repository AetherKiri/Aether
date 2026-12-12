// Modern URL handling for the pinned Unity 2017 and 2018 iOS players.
#import <UIKit/UIKit.h>
#import <WebKit/WebKit.h>
#include "Unity/UnityInterface.h"

// Both pinned SDKs keep a heap pointer in the first word of core::basic_string.
// A null pointer selects the inline UTF-8 buffer in the second word.
struct AetherLegacyURL {
    const char *heap;
    char inline_text[16];
};

namespace {
constexpr int browser_pause_reason = 2;
static __weak WKWebView *active_browser;

NSURL *url_from_string(const AetherLegacyURL &value) {
    NSString *text = [NSString stringWithUTF8String:value.heap ? value.heap : value.inline_text];
    return text.length ? [NSURL URLWithString:text] : nil;
}

void open_externally(NSURL *url) {
    [UIApplication.sharedApplication openURL:url options:@{} completionHandler:nil];
}

void load_url(WKWebView *browser, NSURL *url) {
    if (url.isFileURL) {
        [browser loadFileURL:url allowingReadAccessToURL:url.URLByDeletingLastPathComponent];
    } else {
        [browser loadRequest:[NSURLRequest requestWithURL:url]];
    }
}
}

void set_player_pause(int reason, bool pause) __asm("__Z14SetPlayerPause11PlayerPauseb");
void open_legacy_url(const AetherLegacyURL &value) __asm("__Z7OpenURLRKN4core12basic_stringIcNS_20StringStorageDefaultIcEEEE");
void open_legacy_url_in_game(const AetherLegacyURL &value) __asm("__Z13OpenURLInGameRKN4core12basic_stringIcNS_20StringStorageDefaultIcEEEE");

void open_legacy_url(const AetherLegacyURL &value) {
    NSURL *url = url_from_string(value);
    if (url) dispatch_async(dispatch_get_main_queue(), ^{ open_externally(url); });
}

void open_legacy_url_in_game(const AetherLegacyURL &value) {
    NSURL *url = url_from_string(value);
    if (!url) return;
    dispatch_async(dispatch_get_main_queue(), ^{
        NSString *scheme = url.scheme.lowercaseString;
        if (!url.isFileURL && ![scheme isEqualToString:@"https"] && ![scheme isEqualToString:@"http"]) {
            open_externally(url);
            return;
        }
        if (WKWebView *browser = active_browser) {
            load_url(browser, url);
            return;
        }
        UIViewController *presenter = UnityGetGLViewController();
        while (presenter.presentedViewController) presenter = presenter.presentedViewController;
        if (!presenter.viewIfLoaded.window || presenter.isBeingDismissed) return;

        WKWebView *browser = [[WKWebView alloc] initWithFrame:CGRectZero configuration:[WKWebViewConfiguration new]];
        UIViewController *page = [UIViewController new];
        page.view = browser;
        page.title = url.host;
        UINavigationController *navigation = [[UINavigationController alloc] initWithRootViewController:page];
        navigation.modalPresentationStyle = UIModalPresentationFullScreen;
        __weak UINavigationController *weak_navigation = navigation;
        UIAction *done = [UIAction actionWithHandler:^(__unused UIAction *action) {
            active_browser = nil;
            [weak_navigation dismissViewControllerAnimated:YES completion:^{ set_player_pause(browser_pause_reason, false); }];
        }];
        page.navigationItem.rightBarButtonItem = [[UIBarButtonItem alloc]
            initWithBarButtonSystemItem:UIBarButtonSystemItemDone primaryAction:done];
        active_browser = browser;
        load_url(browser, url);
        [presenter presentViewController:navigation animated:YES completion:^{ set_player_pause(browser_pause_reason, true); }];
    });
}
