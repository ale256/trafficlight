#import "strings.h"

// Simplified Chinese. Keyed by the English, so the code reads as English and
// only this table has to be kept in step.
static NSDictionary *ZH(void) {
    static NSDictionary *t;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ t = @{
        // states
        @"waiting on you": @"等你输入",
        @"error":          @"出错",
        @"just finished":  @"刚完成",
        @"working":        @"正在跑",
        @"idle":           @"空闲",
        @"lost":           @"失联",
        // menu bar
        @"No active sessions": @"没有活动的 session",
        @"All idle":           @"全部空闲",
        @"Dismiss %@? Press . again": @"清掉「%@」？再按一次 . 确认",
        @"Dismiss this light?": @"清掉这盏灯？",
        @"Press keypad . again within 3 seconds to confirm": @"3 秒内再按一次小键盘「.」确认",
        @"Dismiss one light":  @"清掉某一盏灯",
        @"Rename one light":   @"重命名某一盏灯",
        @"Desktop panel":      @"桌面悬浮窗",
        @"　Auto-hide when idle": @"　空闲时自动隐藏",
        @"Number pad opens sessions (Num switches)": @"小键盘操作盘（按 Num 切换）",
        @"Keyboard: %@":          @"键盘：%@",
        @"Keyboard light ring":    @"键盘灯环",
        @"　Knob scrolls in small steps": @"　旋钮小步滚动",
        @"　Knob switches lights": @"　旋钮切换任务灯",
        @"Agent keys show and open sessions": @"Codex 键显示并打开任务",
        @"　Big light shows the overall state": @"　灯带显示整体状态",
        @"　Not answering; try replugging it": @"　键盘没有回应，重新插一下试试",
        @"　Another program is holding it": @"　被另一个程序占用着",
        @"Button A opens: %@":           @"A 键打开：%@",
        @"Next session that wants you":  @"下一个需要处理的任务",
        @"Choose an app…":               @"选择应用…",
        @"Which app should button A open?": @"选择按下 A 键时打开的应用",
        @"Dismiss every light":   @"清掉所有灯",
        @"Quit TrafficLight":     @"退出 TrafficLight",
        // panel
        @"Hide the panel":      @"隐藏悬浮窗",
        @"Reset the panel size": @"恢复悬浮窗默认大小",
        @"Dismiss %@":          @"清掉 %@ 这盏灯",
        @"Rename…":             @"重命名…",
        @"Reveal in Finder":    @"在 Finder 中显示",
        @"%lu active / %lu":    @"%lu 活动 / %lu",
        @"%lu active · %lu more": @"%lu 活动 · 还有 %lu",
        // rename sheet
        @"Name this light":                  @"给这盏灯起个名字",
        @"Leave it empty to go back to: %@": @"留空恢复默认:%@",
        @"OK":     @"确定",
        @"Cancel": @"取消",
        // reporter
        @"no directory":   @"无目录",
        @"running: %@":    @"仍在跑:%@",
        @"%lu running: %@": @"%lu 个仍在跑:%@",
    }; });
    return t;
}

static BOOL WantsChinese(void) {
    static BOOL zh;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        NSString *forced = NSProcessInfo.processInfo.environment[@"TL_LANG"];
        NSString *lang = forced.length ? forced
                       : (NSLocale.preferredLanguages.firstObject ?: @"en");
        zh = [lang hasPrefix:@"zh"];
    });
    return zh;
}

NSString *TLStr(NSString *english) {
    if (!WantsChinese()) return english;
    return ZH()[english] ?: english;
}
