// Shared read side. See session.h.

#import "session.h"

const NSTimeInterval kStaleAfter = 900;

NSString *StateDir(void) {
    // TL_DIR exists so the tests can run against a scratch directory —
    // NSHomeDirectory() ignores $HOME, so there's no other way to redirect it.
    NSString *override = NSProcessInfo.processInfo.environment[@"TL_DIR"];
    if (override.length) return override;
    return [NSHomeDirectory() stringByAppendingPathComponent:@".trafficlight/sessions"];
}

// The name you give a light lives outside its state file: `tl` rewrites that
// file on every hook, so anything stored in it would be gone within the second.
// This sidecar maps state-file basename -> your name for it, and only the menu
// bar app ever writes it.
NSString *NamesFile(void) {
    return [[StateDir() stringByDeletingLastPathComponent]
            stringByAppendingPathComponent:@"names.json"];
}

NSDictionary *Aliases(void) {
    NSData *d = [NSData dataWithContentsOfFile:NamesFile()];
    id obj = d ? [NSJSONSerialization JSONObjectWithData:d options:0 error:NULL] : nil;
    return [obj isKindOfClass:NSDictionary.class] ? obj : @{};
}

NSString *AliasKey(NSString *path) {
    return [path.lastPathComponent stringByDeletingPathExtension];
}

// What a light is called before you name it. The window's own title where the
// agent keeps one — the desktop app's session title, a Codex thread's name,
// a Cursor conversation's — because four sessions in one repo are four rows
// called after the same directory otherwise. The directory where it does not.
NSString *DefaultName(NSDictionary *s) {
    NSString *title = s[@"title"];
    if ([title isKindOfClass:NSString.class] && title.length) return title;
    return s[@"project"] ?: @"?";
}

// What a row calls this session: the name you gave it, else the default.
NSString *DisplayName(NSDictionary *s) {
    NSString *name = s[@"name"];
    return name.length ? name : DefaultName(s);
}

// Sort order = how badly the state wants your attention.
NSInteger Rank(NSString *state) {
    if ([state isEqualToString:@"waiting"]) return 0;
    if ([state isEqualToString:@"error"])   return 1;
    if ([state isEqualToString:@"done"])    return 2;
    if ([state isEqualToString:@"running"]) return 3;
    if ([state isEqualToString:@"idle"])    return 4;
    return 5;
}

// What the light actually shows, after time-based decay of the recorded state.
// A finish does not decay: yellow stays yellow until you go back to that
// session. Only an actual Notification — a permission prompt, an idle nag —
// turns a light red, because only then is the agent genuinely blocked on you.
NSString *Effective(NSString *raw, NSTimeInterval age) {
    if ([raw isEqualToString:@"running"] && age > kStaleAfter) return @"stale";
    return raw;
}

NSArray<NSDictionary *> *ReadSessions(void) {
    NSFileManager *fm = NSFileManager.defaultManager;
    NSString *dir = StateDir();
    NSMutableArray *out = [NSMutableArray array];
    NSTimeInterval now = [NSDate date].timeIntervalSince1970;
    NSDictionary *names = Aliases();

    for (NSString *name in [fm contentsOfDirectoryAtPath:dir error:NULL]) {
        if (![name hasSuffix:@".json"]) continue;
        NSString *path = [dir stringByAppendingPathComponent:name];
        NSData *d = [NSData dataWithContentsOfFile:path];
        if (!d) continue;
        NSDictionary *r = [NSJSONSerialization JSONObjectWithData:d options:0 error:NULL];
        if (![r isKindOfClass:NSDictionary.class]) continue;

        // age  = silence, drives the stale rule and pruning.
        // held = how long the light has meant what it means, which is what a row
        //        shows. Files written before `since` existed fall back.
        NSTimeInterval age = now - [r[@"updated"] doubleValue];
        NSTimeInterval since = [r[@"since"] doubleValue];
        NSMutableDictionary *m = [r mutableCopy];
        m[@"path"] = path;
        m[@"id"] = AliasKey(path);
        m[@"age"] = @(age);
        m[@"held"] = @(since > 0 ? now - since : age);
        m[@"effective"] = Effective(r[@"state"] ?: @"idle", age);
        NSString *alias = names[AliasKey(path)];
        if ([alias isKindOfClass:NSString.class] && alias.length) m[@"name"] = alias;
        [out addObject:m];
    }

    return [out sortedArrayUsingComparator:^NSComparisonResult(NSDictionary *a, NSDictionary *b) {
        NSInteger ra = Rank(a[@"effective"]), rb = Rank(b[@"effective"]);
        if (ra != rb) return ra < rb ? NSOrderedAscending : NSOrderedDescending;
        return [a[@"held"] doubleValue] < [b[@"held"] doubleValue] ? NSOrderedAscending : NSOrderedDescending;
    }];
}
