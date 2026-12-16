#import <AppKit/AppKit.h>

// The releases page includes pre-releases. Open it only on a menu click.
void CheckPairUpdates(void) {
    NSURL *releases = [NSURL URLWithString:@"https://github.com/JiayuStudio/MiniToo-Stereo/releases"];
    if (![NSWorkspace.sharedWorkspace openURL:releases]) {
        NSAlert *alert = [NSAlert new];
        alert.messageText = @"未能打开 GitHub 发布页";
        alert.informativeText = releases.absoluteString;
        [alert runModal];
    }
}
