// tl — traffic light reporter.
//
// Invoked from agent hooks; writes one JSON state file per session into
// ~/.trafficlight/sessions/. The menu bar app only reads those files, so this
// side stays dumb and fast: no locking, no daemon, no IPC.
//
//   tl report --agent claude --event PreToolUse [--state running] [--session ID]
//   tl end    --agent claude [--session ID]
//   tl cursor                 -- read Cursor's lights out of its state database
//   tl list | tl clear | tl dir | tl log

#import <Foundation/Foundation.h>
#import <sqlite3.h>
#import "strings.h"

static NSString *StateDir(void) {
    // TL_DIR exists so the tests can run against a scratch directory —
    // NSHomeDirectory() ignores $HOME, so there's no other way to redirect it.
    NSString *override = NSProcessInfo.processInfo.environment[@"TL_DIR"];
    if (override.length) return override;
    return [NSHomeDirectory() stringByAppendingPathComponent:@".trafficlight/sessions"];
}

// Every invocation leaves a line behind. Hooks fire out of sight, so when a
// light gets stuck the only way to tell "wrong state written" from "event never
// arrived" is a record of what actually showed up.
static void AppendLog(NSString *line) {
    NSString *path = [[StateDir() stringByDeletingLastPathComponent]
                      stringByAppendingPathComponent:@"events.log"];
    NSFileManager *fm = NSFileManager.defaultManager;
    NSDictionary *attrs = [fm attributesOfItemAtPath:path error:NULL];
    if (attrs.fileSize > 256 * 1024) [fm removeItemAtPath:path error:NULL];

    NSDateFormatter *fmt = [[NSDateFormatter alloc] init];
    fmt.dateFormat = @"MM-dd HH:mm:ss";
    NSString *stamped = [NSString stringWithFormat:@"%@ %@\n",
                         [fmt stringFromDate:[NSDate date]], line];
    NSData *data = [stamped dataUsingEncoding:NSUTF8StringEncoding];

    NSFileHandle *fh = [NSFileHandle fileHandleForWritingAtPath:path];
    if (!fh) { [data writeToFile:path atomically:YES]; return; }
    [fh seekToEndOfFile];
    [fh writeData:data];
    [fh closeFile];
}

// The names given to lights in the menu bar app live here, one sidecar for all
// sessions, keyed by state-file basename. Read-only from this side: `tl` never
// renames anything, it just shows what the lights are actually called.
static NSDictionary *Aliases(void) {
    NSString *path = [[StateDir() stringByDeletingLastPathComponent]
                      stringByAppendingPathComponent:@"names.json"];
    NSData *d = [NSData dataWithContentsOfFile:path];
    id obj = d ? [NSJSONSerialization JSONObjectWithData:d options:0 error:NULL] : nil;
    return [obj isKindOfClass:NSDictionary.class] ? obj : @{};
}

static NSDictionary *ParseArgs(NSArray<NSString *> *argv) {
    NSMutableDictionary *out = [NSMutableDictionary dictionary];
    for (NSUInteger i = 0; i < argv.count; i++) {
        NSString *a = argv[i];
        if (![a hasPrefix:@"--"]) continue;
        NSString *key = [a substringFromIndex:2];
        NSString *next = (i + 1 < argv.count) ? argv[i + 1] : nil;
        if (next && ![next hasPrefix:@"--"]) { out[key] = next; i++; }
        else { out[key] = @"true"; }
    }
    return out;
}

static NSDictionary *DecodeJSON(NSData *data) {
    if (data.length == 0) return @{};
    id obj = [NSJSONSerialization JSONObjectWithData:data options:0 error:NULL];
    return [obj isKindOfClass:NSDictionary.class] ? obj : @{};
}

// Claude Code hooks put the payload on stdin; Codex's `notify` passes it as a
// trailing argv entry. Accept either.
//
// Reading stdin has to be guarded. A hook hands us the payload and closes, so
// the read ends — but run by hand, or from a harness that passes its own idle
// pipe down, stdin is a descriptor nobody will ever write to or close, and a
// plain read would hang there for ever. A tty is the obvious case; select()
// covers the rest, since a payload that is coming is already waiting by the
// time we get here.
static NSDictionary *ReadPayload(NSArray<NSString *> *argv) {
    for (NSString *a in argv) {
        if (![a hasPrefix:@"{"]) continue;
        NSDictionary *d = DecodeJSON([a dataUsingEncoding:NSUTF8StringEncoding]);
        if (d.count) return d;
    }
    if (isatty(0)) return @{};

    fd_set in;
    FD_ZERO(&in);
    FD_SET(0, &in);
    struct timeval wait = {.tv_sec = 0, .tv_usec = 250 * 1000};
    if (select(1, &in, NULL, NULL, &wait) <= 0) return @{};

    return DecodeJSON([[NSFileHandle fileHandleWithStandardInput] readDataToEndOfFile]);
}

// Which light each hook event means. Unknown events count as "working", on the
// theory that an agent emitting events is an agent doing something.
static NSString *StateForEvent(NSString *event) {
    if ([event isEqualToString:@"SessionStart"]) return @"idle";
    if ([event isEqualToString:@"Notification"]) return @"waiting";
    if ([event isEqualToString:@"Stop"]) return @"done";
    if ([event isEqualToString:@"agent-turn-complete"]) return @"done";
    return @"running";
}

static BOOL ToolErrored(NSDictionary *payload) {
    id resp = payload[@"tool_response"];
    if (![resp isKindOfClass:NSDictionary.class]) return NO;
    id flag = resp[@"is_error"];
    if ([flag respondsToSelector:@selector(boolValue)] && [flag boolValue]) return YES;
    return resp[@"error"] != nil;
}

// Session ids and agent names become filenames, so keep them boring.
// djb2, just enough to keep two same-named directories apart.
static NSString *ShortHash(NSString *s) {
    unsigned long h = 5381;
    for (NSUInteger i = 0; i < s.length; i++) h = ((h << 5) + h) + [s characterAtIndex:i];
    return [NSString stringWithFormat:@"%06lx", h & 0xffffff];
}

static NSString *Slug(NSString *s) {
    NSCharacterSet *bad = [[NSCharacterSet characterSetWithCharactersInString:
        @"abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-_"] invertedSet];
    NSString *out = [[s componentsSeparatedByCharactersInSet:bad] componentsJoinedByString:@"-"];
    if (out.length == 0) return @"unknown";
    return out.length > 80 ? [out substringToIndex:80] : out;
}

// A session with no project of its own — a plain chat, or one whose harness
// sends no cwd with the hook — leaves the cwd fallback pointing at the config
// directory itself. That is not a project: the light would come out named
// ".claude" and reveal ~/.claude in Finder. It still gets a light, just one
// labelled for what it is, with nothing to reveal.
static NSString *NoProject(void) { return TLStr(@"no directory"); }

static BOOL Rootless(NSString *cwd) {
    if (!cwd.length) return YES;
    NSString *config = [[NSHomeDirectory() stringByAppendingPathComponent:@".claude"]
                        stringByStandardizingPath];
    return [cwd.stringByStandardizingPath isEqualToString:config];
}

// When this light last changed meaning. `updated` moves on every report, so it
// answers "when did we last hear from this session" — the wrong question for a
// row that shows how long something has been going on. Shared by both writers so
// the rule cannot drift between them.
static NSTimeInterval SinceFor(NSDictionary *prev, NSString *state,
                               NSTimeInterval now, BOOL restarted) {
    NSTimeInterval since = [prev[@"since"] doubleValue];
    BOOL changed = ![state isEqualToString:(prev[@"state"] ?: @"")];
    return (since <= 0 || changed || restarted) ? now : since;
}

static void WriteRecord(NSString *dir, NSString *file, NSDictionary *record) {
    [NSFileManager.defaultManager createDirectoryAtPath:dir
                            withIntermediateDirectories:YES attributes:nil error:NULL];
    NSData *out = [NSJSONSerialization dataWithJSONObject:record options:0 error:NULL];
    // NSDataWritingAtomic = write to a temp file then rename, so the menu bar
    // never reads a half-written record.
    [out writeToFile:file options:NSDataWritingAtomic error:NULL];
}

// Cursor's state database. Every conversation it has open has a row here, on
// this machine — including the ones belonging to a Remote-SSH window, whose
// agent runs on the far end, because a window's interface is local even when its
// backend is not.
//
// That is the whole reason this exists. Cursor's hooks are read and run wherever
// the window's backend lives, so a remote window looks for hooks in that
// machine's ~/.claude/settings.json, finds ours nowhere, and reports nothing —
// and no local config can change it. The database is local either way.
//
// It is the better source even for local windows. Cursor's event map has no
// entry for `Notification` or `PermissionRequest` — it says so in its own log —
// so a hook-fed Cursor light can never go red. `hasBlockingPendingActions` can.
static NSString *CursorDB(void) {
    NSString *override = NSProcessInfo.processInfo.environment[@"TL_CURSOR_DB"];
    if (override.length) return override;
    return [NSHomeDirectory() stringByAppendingPathComponent:
            @"Library/Application Support/Cursor/User/globalStorage/state.vscdb"];
}

static NSDictionary *DictAt(NSDictionary *d, NSString *key) {
    id v = d[key];
    return [v isKindOfClass:NSDictionary.class] ? v : nil;
}

static NSString *StringAt(NSDictionary *d, NSString *key) {
    id v = d[key];
    return ([v isKindOfClass:NSString.class] && [v length]) ? v : nil;
}

// What a conversation's row says it is doing. Nothing is exactly the point for a
// finished conversation you have already read: it stops being news, so it stops
// being a light.
static NSString *CursorState(NSDictionary *v) {
    if ([v[@"hasBlockingPendingActions"] boolValue]) return @"waiting";
    if ([v[@"unfinishedRunAt"] doubleValue] > 0)      return @"running";
    if ([v[@"hasUnreadMessages"] boolValue])          return @"done";
    return nil;
}

// One pass over that database: every conversation worth a light gets its record
// rewritten, and every Cursor record that no longer has one is dropped. Called
// on a timer, so it has to be the whole truth about Cursor each time rather than
// an increment on the last pass.
static int CursorScan(NSString *dir) {
    NSString *path = CursorDB();
    if (![NSFileManager.defaultManager fileExistsAtPath:path]) return 0;

    // Read-only, and said so in the URI, because Cursor is writing to this file
    // the entire time we are reading it.
    NSString *uri = [NSString stringWithFormat:@"file:%@?mode=ro",
                     [path stringByAddingPercentEncodingWithAllowedCharacters:
                      NSCharacterSet.URLPathAllowedCharacterSet]];
    sqlite3 *db = NULL;
    if (sqlite3_open_v2(uri.UTF8String, &db, SQLITE_OPEN_READONLY | SQLITE_OPEN_URI,
                        NULL) != SQLITE_OK) {
        if (db) sqlite3_close(db);
        return 1;
    }

    // Subagent rows are a conversation's internal business, not a session of
    // yours, and anything untouched for half a day is not a light either.
    const char *sql =
        "SELECT composerId, value, lastUpdatedAt FROM composerHeaders "
        "WHERE COALESCE(isArchived,0)=0 AND COALESCE(isSubagent,0)=0 "
        "AND lastUpdatedAt > ? ORDER BY lastUpdatedAt DESC LIMIT 200";
    sqlite3_stmt *st = NULL;
    if (sqlite3_prepare_v2(db, sql, -1, &st, NULL) != SQLITE_OK) {
        sqlite3_close(db);
        return 1;
    }
    NSTimeInterval now = [NSDate date].timeIntervalSince1970;
    sqlite3_bind_int64(st, 1, (sqlite3_int64)((now - 12 * 3600) * 1000));

    NSMutableSet *live = [NSMutableSet set];
    while (sqlite3_step(st) == SQLITE_ROW) {
        const char *cid = (const char *)sqlite3_column_text(st, 0);
        const char *val = (const char *)sqlite3_column_text(st, 1);
        if (!cid || !val) continue;
        NSDictionary *v = DecodeJSON([@(val) dataUsingEncoding:NSUTF8StringEncoding]);
        NSString *state = CursorState(v);
        if (!state) continue;

        NSString *session = @(cid);
        NSString *file = [dir stringByAppendingPathComponent:
                          [NSString stringWithFormat:@"cursor-%@.json", Slug(session)]];
        [live addObject:file.lastPathComponent];

        // A remote workspace has a path, but not one this machine can open, so
        // it gets no cwd — same as a session with no project at all, and for the
        // same reason: there is nothing here to reveal.
        NSDictionary *uriv = DictAt(DictAt(v, @"workspaceIdentifier"), @"uri");
        NSString *fsPath = StringAt(uriv, @"path") ?: StringAt(uriv, @"fsPath");
        BOOL local = [StringAt(uriv, @"scheme") isEqualToString:@"file"];
        NSString *cwd = (local && fsPath) ? fsPath : @"";

        // Cursor titles its own conversations, which beats naming every light
        // after a directory two of them share.
        NSString *project = StringAt(v, @"name") ?: fsPath.lastPathComponent ?: NoProject();
        NSString *detail = StringAt(v, @"subtitle") ?: @"";
        if (detail.length > 60) detail = [[detail substringToIndex:60]
                                          stringByAppendingString:@"…"];

        // "When did we last hear from this session", which for a row means when
        // it last said something new: Cursor stamps lastUpdatedAt as a turn
        // begins, and rewrites the subtitle as tools run. A row that has gone
        // quiet stops refreshing, and the light ages out on the app's ordinary
        // stale rule. That matters, because unfinishedRunAt can be left set on a
        // conversation abandoned mid-run — without this it would glow green for
        // ever. On first sight the stamp is all we have, which is the honest
        // answer for exactly those abandoned rows.
        NSTimeInterval stamp = sqlite3_column_int64(st, 2) / 1000.0;
        NSDictionary *prev = DecodeJSON([NSData dataWithContentsOfFile:file]);
        NSString *pulse = [NSString stringWithFormat:@"%@|%@|%.0f", state, detail, stamp];
        NSTimeInterval updated = stamp;
        if ([prev[@"pulse"] isEqualToString:pulse]) updated = [prev[@"updated"] doubleValue];
        else if (prev.count) updated = now;

        WriteRecord(dir, file, @{
            @"agent": @"cursor", @"session": session, @"state": state, @"event": @"",
            @"turn": [state isEqualToString:@"running"] ? @"active" : @"ended",
            @"cwd": cwd, @"project": project, @"detail": detail, @"pulse": pulse,
            @"updated": @(updated), @"since": @(SinceFor(prev, state, now, NO)),
        });
    }
    sqlite3_finalize(st);
    sqlite3_close(db);

    // Whatever Cursor no longer calls a light stops being one — you read the
    // reply, or archived the conversation. Nothing else writes cursor records.
    NSFileManager *fm = NSFileManager.defaultManager;
    for (NSString *name in [fm contentsOfDirectoryAtPath:dir error:NULL])
        if ([name hasPrefix:@"cursor-"] && [name hasSuffix:@".json"] &&
            ![live containsObject:name])
            [fm removeItemAtPath:[dir stringByAppendingPathComponent:name] error:NULL];
    return 0;
}

int main(int argc, const char *argv[]) { @autoreleasepool {
    NSArray *all = [[NSProcessInfo processInfo].arguments subarrayWithRange:
                    NSMakeRange(1, [NSProcessInfo processInfo].arguments.count - 1)];
    NSString *cmd = all.count ? all[0] : @"report";
    NSDictionary *opt = ParseArgs(all.count ? [all subarrayWithRange:NSMakeRange(1, all.count - 1)] : @[]);
    NSFileManager *fm = NSFileManager.defaultManager;
    NSString *dir = StateDir();

    if ([cmd isEqualToString:@"dir"]) { printf("%s\n", dir.UTF8String); return 0; }
    if ([cmd isEqualToString:@"cursor"]) return CursorScan(dir);

    if ([cmd isEqualToString:@"log"]) {
        NSString *path = [[dir stringByDeletingLastPathComponent]
                          stringByAppendingPathComponent:@"events.log"];
        NSString *text = [NSString stringWithContentsOfFile:path
                                                   encoding:NSUTF8StringEncoding error:NULL];
        NSArray *lines = [text componentsSeparatedByString:@"\n"];
        NSUInteger tail = [opt[@"n"] intValue] ?: 40;
        for (NSUInteger i = lines.count > tail ? lines.count - tail : 0; i < lines.count; i++)
            if ([lines[i] length]) printf("%s\n", [lines[i] UTF8String]);
        return 0;
    }

    if ([cmd isEqualToString:@"list"] || [cmd isEqualToString:@"clear"]) {
        NSDictionary *names = Aliases();
        for (NSString *name in [fm contentsOfDirectoryAtPath:dir error:NULL]) {
            if (![name hasSuffix:@".json"]) continue;
            NSString *path = [dir stringByAppendingPathComponent:name];
            if ([cmd isEqualToString:@"clear"]) { [fm removeItemAtPath:path error:NULL]; continue; }
            NSData *d = [NSData dataWithContentsOfFile:path];
            NSDictionary *r = d ? [NSJSONSerialization JSONObjectWithData:d options:0 error:NULL] : nil;
            id alias = names[[name stringByDeletingPathExtension]];
            if (![alias isKindOfClass:NSString.class] || ![alias length]) alias = nil;
            printf("%-9s %-8s %s\n",
                   [(r[@"state"] ?: @"?") UTF8String],
                   [(r[@"agent"] ?: @"?") UTF8String],
                   [(alias ?: r[@"project"] ?: @"?") UTF8String]);
        }
        return 0;
    }

    NSDictionary *payload = ReadPayload(all);
    NSString *agent = opt[@"agent"] ?: @"claude";
    NSString *event = opt[@"event"] ?: @"";
    NSString *cwd = opt[@"cwd"] ?: payload[@"cwd"] ?: fm.currentDirectoryPath;

    // Cursor runs this same hook line — it reads Claude Code's settings and maps
    // its own events onto Claude's names, so nothing in the config can tell the
    // two apart. Its version stamp can. Drop those events on the floor: `tl
    // cursor` reads Cursor's state database, which knows more than these hooks
    // do, and two writers on one record would only fight over the clock.
    if ([payload[@"cursor_version"] isKindOfClass:NSString.class]) return 0;

    NSString *session = opt[@"session"] ?: payload[@"session_id"]
                        ?: NSProcessInfo.processInfo.environment[@"TL_SESSION"]
                        ?: [NSString stringWithFormat:@"%@-%@", cwd.lastPathComponent, ShortHash(cwd)];

    NSString *file = [dir stringByAppendingPathComponent:
                      [NSString stringWithFormat:@"%@-%@.json", Slug(agent), Slug(session)]];

    // Named after the directory it runs in, except when there isn't one worth
    // naming. The blank cwd is deliberate: it disables "Reveal in Finder" for
    // this row rather than opening the config directory.
    NSString *project = cwd.lastPathComponent ?: @"?";
    if (Rootless(cwd)) { cwd = @""; project = NoProject(); }

    if ([cmd isEqualToString:@"end"] || [event isEqualToString:@"SessionEnd"]) {
        [fm removeItemAtPath:file error:NULL];
        AppendLog([NSString stringWithFormat:@"%@ %@ %@ -> gone",
                   agent, project, event.length ? event : @"end"]);
        return 0;
    }

    NSDictionary *prev = DecodeJSON([NSData dataWithContentsOfFile:file]);

    // Whether the main turn is still going. Sticky, because the events that
    // arrive in the middle — tool calls, subagents — can't tell you on their
    // own, and a background subagent keeps firing them long after you're up.
    NSString *turn = prev[@"turn"] ?: @"active";
    if ([event isEqualToString:@"UserPromptSubmit"]) turn = @"active";
    if ([event isEqualToString:@"Stop"] || [event isEqualToString:@"agent-turn-complete"] ||
        [event isEqualToString:@"SessionStart"]) turn = @"ended";

    NSString *state = opt[@"state"] ?: StateForEvent(event);
    if ([event isEqualToString:@"PostToolUse"] && ToolErrored(payload)) state = @"error";

    // A subagent finishing after the turn already ended is a background agent
    // wrapping up — a finish, not activity. Calling it "running" is what leaves
    // a session glowing yellow until the 15-minute stale timeout, long after it
    // actually stopped. Unless you're being asked for permission: then the
    // background agent is beside the point and the red light stands.
    if ([event isEqualToString:@"SubagentStop"] && [turn isEqualToString:@"ended"]) {
        if ([prev[@"state"] isEqualToString:@"waiting"]) return 0;
        state = @"done";
    }

    // Anything that fires after the turn ended is background work: a
    // backgrounded command, a monitor, a subagent tidying up. It must not pull
    // the light back to "running" — the agent you were talking to has stopped,
    // and the finish (or the question it left you) is the true state until you
    // type again. Not writing at all also leaves `updated` alone, so the light
    // keeps aging honestly.
    NSString *held = prev[@"state"] ?: @"";
    if ([turn isEqualToString:@"ended"] && [state isEqualToString:@"running"] &&
        ([held isEqualToString:@"done"] || [held isEqualToString:@"waiting"] ||
         [held isEqualToString:@"error"])) {
        return 0;
    }

    // `updated` moves on every single hook, so it answers "when did we last hear
    // from this session", not "how long has it been doing this" — which is the
    // number worth showing. `since` is when the light last changed meaning: it
    // survives the tool calls that keep a running session running, and only
    // resets when the state actually changes or a new turn begins.
    NSTimeInterval now = [NSDate date].timeIntervalSince1970;
    BOOL restarted = [event isEqualToString:@"UserPromptSubmit"] &&
                     [prev[@"turn"] isEqualToString:@"ended"];
    NSTimeInterval since = SinceFor(prev, state, now, restarted);

    // Detail line for the dropdown: whatever this event says about right now.
    NSString *detail = payload[@"tool_name"] ?: @"";
    if ([payload[@"message"] isKindOfClass:NSString.class]) detail = payload[@"message"];
    if (detail.length > 60) detail = [[detail substringToIndex:60] stringByAppendingString:@"…"];

    NSDictionary *record = @{
        @"agent": agent, @"session": session, @"state": state, @"event": event,
        @"turn": turn,
        @"cwd": cwd, @"project": project, @"detail": detail,
        @"updated": @(now), @"since": @(since),
    };
    AppendLog([NSString stringWithFormat:@"%@ %@ %@ -> %@",
               agent, project, event.length ? event : @"(none)", state]);

    WriteRecord(dir, file, record);
    return 0;
}}
