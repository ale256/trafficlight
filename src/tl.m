// tl — traffic light reporter.
//
// Invoked from agent hooks; writes one JSON state file per session into
// ~/.trafficlight/sessions/. The menu bar app only reads those files, so this
// side stays dumb and fast: no locking, no daemon, no IPC.
//
//   tl report --agent claude --event PreToolUse [--state running] [--session ID]
//   tl end    --agent claude [--session ID]
//   tl cursor                 -- read Cursor's lights out of its state database
//   tl serve                  -- the same lights in a browser, for a phone
//   tl list | tl clear | tl dir | tl log

#import <Foundation/Foundation.h>
#import <sqlite3.h>
#include <sys/sysctl.h>
#import "serve.h"
#import "session.h"
#import "strings.h"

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

// Tools that stop and ask you something. The turn is still open while they
// wait, so no Stop fires and the idle Notification is a minute away — but the
// agent cannot move until you answer, which is exactly what red means. Green
// here is the lie that leaves a question sitting unanswered in a window you are
// not looking at.
//
// The mcp__ ones are the desktop app's own. They put up their approval dialog
// from inside the call, past Claude Code's permission prompt, so for them no
// Notification comes at all, however long you take. Full names, not a match on
// "request_access": Google Drive has one too, and it mails the file's owner.
static BOOL AsksYou(NSString *tool) {
    return [@[@"AskUserQuestion", @"ExitPlanMode",
              @"mcp__computer-use__request_access",
              @"mcp__computer-use__request_full_control",
              @"mcp__Claude_Browser__request_access",
              @"mcp__ccd_directory__request_directory"] containsObject:tool ?: @""];
}

// The question itself, or the reason given for an approval, when the tool
// carries one, so the row can say what it is waiting on rather than which tool
// is doing the waiting.
static NSString *Asked(NSDictionary *payload) {
    id input = payload[@"tool_input"];
    if (![input isKindOfClass:NSDictionary.class]) return nil;
    if ([input[@"reason"] isKindOfClass:NSString.class] && [input[@"reason"] length])
        return input[@"reason"];
    id qs = input[@"questions"];
    if (![qs isKindOfClass:NSArray.class] || ![qs count]) return nil;
    id q = [qs firstObject];
    return [q isKindOfClass:NSDictionary.class] && [q[@"question"] isKindOfClass:NSString.class]
           ? q[@"question"] : nil;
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

// A shell command is written the way it was typed, newlines and all, and a row
// has one line to say it in.
static NSString *OneLine(NSString *s) {
    NSArray *words = [s componentsSeparatedByCharactersInSet:
                      NSCharacterSet.whitespaceAndNewlineCharacterSet];
    NSMutableArray *kept = [NSMutableArray array];
    for (NSString *w in words) if (w.length) [kept addObject:w];
    return [kept componentsJoinedByString:@" "];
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

// Whether this command line is Claude Code in print mode: `claude -p`, which
// answers one prompt and exits, with no window for you to go back to. npm
// installs run the same thing as `node …/claude`. `-p` can be folded in with
// `-c` (`-cp`), and whatever follows a bare `--` is the prompt, not an option.
// `*claude` says whether it is Claude Code at all.
static BOOL PrintMode(NSArray<NSString *> *args, BOOL *claude) {
    NSString *name = args.firstObject.lastPathComponent;
    NSUInteger i = 1;
    if (([name isEqualToString:@"node"] || [name isEqualToString:@"bun"]) && args.count > 1) {
        name = [args[1] hasSuffix:@"/claude-code/cli.js"] ? @"claude" : args[1].lastPathComponent;
        i = 2;
    }
    *claude = [name isEqualToString:@"claude"];
    if (!*claude) return NO;
    for (; i < args.count && ![args[i] isEqualToString:@"--"]; i++) {
        if ([args[i] isEqualToString:@"--print"] || [args[i] isEqualToString:@"-p"] ||
            [args[i] isEqualToString:@"-cp"] || [args[i] isEqualToString:@"-pc"]) return YES;
    }
    return NO;
}

// The command line of a process of yours, as it was launched. The kernel hands
// back argc, the path that was exec'd, some padding, then the arguments, each
// ending in a NUL.
static NSArray<NSString *> *ArgsOf(pid_t pid) {
    int mib[3] = { CTL_KERN, KERN_PROCARGS2, pid };
    size_t len = 0;
    if (sysctl(mib, 3, NULL, &len, NULL, 0) != 0 || len <= sizeof(int)) return @[];
    NSMutableData *buf = [NSMutableData dataWithLength:len];
    if (sysctl(mib, 3, buf.mutableBytes, &len, NULL, 0) != 0 || len <= sizeof(int)) return @[];
    const char *p = buf.bytes, *end = p + len;
    int argc;
    memcpy(&argc, p, sizeof argc);
    p += sizeof argc;
    while (p < end && *p) p++;
    while (p < end && !*p) p++;
    NSMutableArray *args = [NSMutableArray array];
    while (p < end && (int)args.count < argc) {
        size_t n = strnlen(p, end - p);
        [args addObject:[[NSString alloc] initWithBytes:p length:n
                                               encoding:NSUTF8StringEncoding] ?: @""];
        p += n + 1;
    }
    return args;
}

// Whether the session this hook belongs to is a `claude -p`. Scripts run those
// by the hundred, each one a light that is gone seconds later, so they stay
// dark unless TL_SHOW_HEADLESS is set. The environment cannot tell them apart —
// one started from a desktop session inherits its CLAUDE_CODE_ENTRYPOINT — but
// the command line does. The nearest Claude Code above us is the one that fired
// the hook; any further up only launched it.
static BOOL Headless(void) {
    NSString *show = NSProcessInfo.processInfo.environment[@"TL_SHOW_HEADLESS"];
    if (show.length && ![show isEqualToString:@"0"]) return NO;
    pid_t pid = getppid();
    for (int hops = 0; pid > 1 && hops < 16; hops++) {
        BOOL claude = NO, print = PrintMode(ArgsOf(pid), &claude);
        if (claude) return print;
        struct kinfo_proc kp;
        size_t len = sizeof kp;
        int mib[4] = { CTL_KERN, KERN_PROC, KERN_PROC_PID, pid };
        if (sysctl(mib, 4, &kp, &len, NULL, 0) != 0 || len == 0) return NO;
        pid = kp.kp_eproc.e_ppid;
    }
    return NO;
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

// Read-only, and said so in the URI, because the app that owns the file is
// writing to it the entire time we are reading it.
static sqlite3 *OpenReadOnly(NSString *path) {
    if (![NSFileManager.defaultManager fileExistsAtPath:path]) return NULL;
    NSString *uri = [NSString stringWithFormat:@"file:%@?mode=ro",
                     [path stringByAddingPercentEncodingWithAllowedCharacters:
                      NSCharacterSet.URLPathAllowedCharacterSet]];
    sqlite3 *db = NULL;
    if (sqlite3_open_v2(uri.UTF8String, &db, SQLITE_OPEN_READONLY | SQLITE_OPEN_URI,
                        NULL) != SQLITE_OK) {
        if (db) sqlite3_close(db);
        return NULL;
    }
    return db;
}

static NSTimeInterval FileTouched(NSString *path) {
    NSDictionary *a = [NSFileManager.defaultManager attributesOfItemAtPath:path error:NULL];
    id when = a[NSFileModificationDate];
    return [when isKindOfClass:NSDate.class] ? [when timeIntervalSince1970] : 0;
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

// Every command Cursor's agent runs gets a file of its own, at
// ~/.cursor/projects/<project>/terminals/<shell>.txt: a short front matter
// block, then that command's output as it arrives. The block is padded to a
// fixed width and rewritten in place, so `status:` appears the moment the
// command ends and nothing below it moves — which makes "has a command, has no
// status" the file's own word that it is still running.
//
// Worth reading because the database says nothing about it. A background
// command is precisely the one that outlives the turn that started it: the
// conversation goes quiet, its light turns yellow, and the training run it
// kicked off an hour ago is still going. These files are where that shows.
static NSString *ShellsRoot(void) {
    NSString *override = NSProcessInfo.processInfo.environment[@"TL_CURSOR_PROJECTS"];
    if (override.length) return override;
    return [NSHomeDirectory() stringByAppendingPathComponent:@".cursor/projects"];
}

// One `key: value` out of a front matter block. Anything Cursor cannot write
// bare — a command, a path with a space in it — is a JSON string, and a
// finished record carries the padding it was rewritten with.
static NSString *FrontMatter(NSString *block, NSString *key) {
    NSString *prefix = [key stringByAppendingString:@": "];
    for (NSString *line in [block componentsSeparatedByString:@"\n"]) {
        if (![line hasPrefix:prefix]) continue;
        NSString *v = [[line substringFromIndex:prefix.length]
                       stringByTrimmingCharactersInSet:
                       NSCharacterSet.whitespaceCharacterSet];
        if (![v hasPrefix:@"\""]) return v.length ? v : nil;
        id s = [NSJSONSerialization JSONObjectWithData:
                [v dataUsingEncoding:NSUTF8StringEncoding]
                options:NSJSONReadingFragmentsAllowed error:NULL];
        return [s isKindOfClass:NSString.class] ? s : nil;
    }
    return nil;
}

static NSTimeInterval Stamp(NSString *iso) {
    static NSISO8601DateFormatter *fmt;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        fmt = [[NSISO8601DateFormatter alloc] init];
        fmt.formatOptions = NSISO8601DateFormatWithInternetDateTime |
                            NSISO8601DateFormatWithFractionalSeconds;
    });
    return iso ? [fmt dateFromString:iso].timeIntervalSince1970 : 0;
}

// Whether the process that block names is still the process it named. Cursor
// quitting mid-command leaves a file that says "running" for ever, so the pid
// has to be asked as well — and asked properly, because pids are recycled and
// one of these files can outlive its process by months. Whatever holds the pid
// now had to already exist when the command was launched; anything that started
// after it is somebody else wearing the number.
static BOOL Alive(pid_t pid, NSTimeInterval started) {
    if (pid <= 0 || started <= 0) return NO;
    struct kinfo_proc kp;
    size_t len = sizeof kp;
    int mib[4] = { CTL_KERN, KERN_PROC, KERN_PROC_PID, pid };
    if (sysctl(mib, 4, &kp, &len, NULL, 0) != 0 || len == 0) return NO;
    return kp.kp_proc.p_starttime.tv_sec <= started + 300;
}

static NSTimeInterval BootedAt(void) {
    struct timeval boot;
    size_t len = sizeof boot;
    int mib[2] = { CTL_KERN, KERN_BOOTTIME };
    if (sysctl(mib, 2, &boot, &len, NULL, 0) != 0) return 0;
    return boot.tv_sec;
}

// Commands still running, by the directory they are running in. Matching on the
// directory rather than on the project folder's name is the point: the name is
// a mangling of the path that we would have to reproduce exactly, and the file
// states the path itself.
//
// Nothing here is a light on its own — a session is a conversation, not a
// shell — so this is only ever the extra sentence on a light that already
// exists, and a command with no conversation to belong to is nobody's business.
static NSDictionary<NSString *, NSArray *> *LiveShells(void) {
    NSFileManager *fm = NSFileManager.defaultManager;
    NSMutableDictionary *out = [NSMutableDictionary dictionary];
    NSString *root = ShellsRoot();
    NSTimeInterval boot = BootedAt();
    NSData *fence = [@"\n---\n" dataUsingEncoding:NSUTF8StringEncoding];

    for (NSString *project in [fm contentsOfDirectoryAtPath:root error:NULL]) {
        NSString *dir = [[root stringByAppendingPathComponent:project]
                         stringByAppendingPathComponent:@"terminals"];
        for (NSString *name in [fm contentsOfDirectoryAtPath:dir error:NULL]) {
            if (![name hasSuffix:@".txt"]) continue;
            NSString *path = [dir stringByAppendingPathComponent:name];

            // A file last written before this boot cannot belong to a process
            // running after it. Most of these are months of dead commands, and
            // this is what keeps a three-second poll from opening all of them.
            NSDictionary *at = [fm attributesOfItemAtPath:path error:NULL];
            if ([at[NSFileModificationDate] timeIntervalSince1970] < boot) continue;

            // Only the block. The rest of the file is the command's entire
            // output, which for a long run is megabytes of it.
            NSFileHandle *fh = [NSFileHandle fileHandleForReadingAtPath:path];
            NSData *head = [fh readDataOfLength:4096];
            [fh closeFile];
            NSRange end = [head rangeOfData:fence options:0
                                      range:NSMakeRange(0, head.length)];
            if (end.location == NSNotFound || end.location < 4) continue;
            NSString *block = [[NSString alloc] initWithData:
                               [head subdataWithRange:NSMakeRange(4, end.location - 4)]
                               encoding:NSUTF8StringEncoding];
            if (!block) continue;

            // No command at all is the terminal you opened yourself, which the
            // agent never ran and this was never about.
            NSString *cmd = FrontMatter(block, @"command");
            NSString *cwd = FrontMatter(block, @"cwd");
            if (!cmd.length || !cwd.length || FrontMatter(block, @"status")) continue;
            NSTimeInterval started = Stamp(FrontMatter(block, @"started_at"));
            if (!Alive(FrontMatter(block, @"pid").intValue, started)) continue;

            // Cursor titles these the way it titles a conversation, and its
            // title beats sixty characters of a shell one-liner.
            NSString *label = FrontMatter(block, @"title") ?: cmd;
            NSString *key = cwd.stringByStandardizingPath;
            NSMutableArray *shells = out[key] ?: (out[key] = [NSMutableArray array]);
            [shells addObject:@{ @"label": OneLine(label), @"started": @(started) }];
        }
    }

    for (NSMutableArray *shells in out.allValues)
        [shells sortUsingComparator:^NSComparisonResult(NSDictionary *a, NSDictionary *b) {
            return [b[@"started"] compare:a[@"started"]];   // newest first
        }];
    return out;
}

// One pass over that database: every conversation worth a light gets its record
// rewritten, and every Cursor record that no longer has one is dropped. Called
// on a timer, so it has to be the whole truth about Cursor each time rather than
// an increment on the last pass.
static int CursorScan(NSString *dir) {
    NSString *path = CursorDB();
    if (![NSFileManager.defaultManager fileExistsAtPath:path]) return 0;
    sqlite3 *db = OpenReadOnly(path);
    if (!db) return 1;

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

    // Cursor writes to this database the whole time it is open — the WAL is
    // where that lands first — so its modification time is the last moment we
    // can say Cursor was there at all. When Cursor quits, this stops moving and
    // every light it owns ages out on the ordinary stale rule.
    NSTimeInterval touched = MAX(FileTouched(path),
                                 FileTouched([path stringByAppendingString:@"-wal"]));

    NSDictionary *shells = LiveShells();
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
        // What a conversation still has running outranks what it last did:
        // a session reads as finished while the run it started an hour ago is
        // very much not, and that is the half you would want to be told.
        NSArray *running = cwd.length ? shells[cwd.stringByStandardizingPath] : nil;
        NSString *detail = StringAt(v, @"subtitle") ?: @"";
        if (running.count == 1)
            detail = [NSString stringWithFormat:TLStr(@"running: %@"),
                      running[0][@"label"]];
        else if (running.count)
            detail = [NSString stringWithFormat:TLStr(@"%lu running: %@"),
                      (unsigned long)running.count, running[0][@"label"]];
        if (detail.length > 60) detail = [[detail substringToIndex:60]
                                          stringByAppendingString:@"…"];

        // "When did we last hear from this session" — the number the app ages a
        // light out on. Not when the row last changed: a conversation can spend
        // twenty minutes inside one long tool call without Cursor rewriting
        // either its lastUpdatedAt or its subtitle, and treating that as silence
        // puts out a light that is very much still running. What silence
        // actually looks like is Cursor being gone, and its database says so —
        // it is written constantly while the app is open. So the freshness of
        // the database is the freshness of every row in it, and the row's own
        // stamp is only the floor, for a conversation older than anything we
        // have seen Cursor do since.
        NSTimeInterval stamp = sqlite3_column_int64(st, 2) / 1000.0;
        NSDictionary *prev = DecodeJSON([NSData dataWithContentsOfFile:file]);
        WriteRecord(dir, file, @{
            @"agent": @"cursor", @"session": session, @"state": state, @"event": @"",
            @"turn": [state isEqualToString:@"running"] ? @"active" : @"ended",
            @"cwd": cwd, @"project": project, @"detail": detail,
            @"updated": @(MAX(stamp, touched)), @"since": @(SinceFor(prev, state, now, NO)),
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

// What the window calls this session, when the agent keeps a name of its own.
// That is what you are looking for in a row — four sessions in one repo are
// four rows called "dpsk" otherwise, and the directory never told them apart.
//
// Claude Code writes the title you see in the sidebar — the one the desktop app
// picks after the first turn, or the one you typed with /rename — into the
// session's transcript as a `custom-title` line, and rewrites it there every
// turn. Every hook names the transcript, so the title is one read of its tail
// away. The tail, because a transcript runs to megabytes: the last such line is
// normally within a few turns of the end, and a record that already carries a
// title only needs to notice a change. The first hook of a session we have no
// record of — a resume — reads back as far as it has to.
static NSString *JSONStringAfter(NSData *d, NSUInteger from, NSString *key) {
    const uint8_t *p = d.bytes;
    NSUInteger end = from;
    while (end < d.length && p[end] != '\n') end++;   // stay on this line
    NSData *k = [[NSString stringWithFormat:@"\"%@\":\"", key]
                 dataUsingEncoding:NSUTF8StringEncoding];
    NSRange r = [d rangeOfData:k options:0 range:NSMakeRange(from, end - from)];
    if (r.location == NSNotFound) return nil;
    NSUInteger start = NSMaxRange(r), i = start;
    for (; i < end && p[i] != '"'; i++) if (p[i] == '\\') i++;
    if (i >= end) return nil;
    NSMutableData *frag = [[@"\"" dataUsingEncoding:NSUTF8StringEncoding] mutableCopy];
    [frag appendData:[d subdataWithRange:NSMakeRange(start, i - start)]];
    [frag appendData:[@"\"" dataUsingEncoding:NSUTF8StringEncoding]];
    id s = [NSJSONSerialization JSONObjectWithData:frag
                                           options:NSJSONReadingFragmentsAllowed error:NULL];
    return ([s isKindOfClass:NSString.class] && [s length]) ? s : nil;
}

static NSString *TranscriptTitle(NSString *path, BOOL thorough) {
    if (!path.length) return nil;
    NSFileHandle *fh = [NSFileHandle fileHandleForReadingAtPath:path];
    if (!fh) return nil;
    NSData *needle = [@"\"type\":\"custom-title\"" dataUsingEncoding:NSUTF8StringEncoding];
    const unsigned long long chunk = 256 * 1024;
    unsigned long long size = [fh seekToEndOfFile];
    unsigned long long limit = thorough ? size : MIN(size, chunk), done = 0;
    // The head of the previous piece rides along, so a line cut by the chunk
    // boundary is read whole.
    NSData *carry = [NSData data];
    NSString *title = nil;
    while (done < limit && !title) {
        unsigned long long n = MIN(chunk, limit - done);
        [fh seekToFileOffset:size - done - n];
        NSMutableData *d = [[fh readDataOfLength:(NSUInteger)n] mutableCopy];
        [d appendData:carry];
        done += n;
        NSRange hit = [d rangeOfData:needle options:NSDataSearchBackwards
                               range:NSMakeRange(0, d.length)];
        if (hit.location != NSNotFound) title = JSONStringAfter(d, hit.location, @"customTitle");
        carry = [d subdataWithRange:NSMakeRange(0, MIN((NSUInteger)4096, d.length))];
    }
    [fh closeFile];
    return title;
}

// The Codex app names a thread the way the desktop app titles a session, and
// keeps it in its own state database, keyed by the thread id its notify payload
// carries. One indexed lookup, nothing to scan. The schema version is part of
// the file name, so the newest file there is the live one.
static NSString *CodexDB(void) {
    NSString *override = NSProcessInfo.processInfo.environment[@"TL_CODEX_DB"];
    if (override.length) return override;
    NSString *dir = [NSHomeDirectory() stringByAppendingPathComponent:@".codex"];
    NSString *best = nil;
    for (NSString *f in [NSFileManager.defaultManager contentsOfDirectoryAtPath:dir error:NULL])
        if ([f hasPrefix:@"state_"] && [f hasSuffix:@".sqlite"] &&
            (!best || [f compare:best options:NSNumericSearch] == NSOrderedDescending))
            best = f;
    return best ? [dir stringByAppendingPathComponent:best] : nil;
}

static NSString *CodexThreadName(NSString *thread) {
    if (!thread.length) return nil;
    NSString *path = CodexDB();
    sqlite3 *db = path ? OpenReadOnly(path) : NULL;
    if (!db) return nil;
    // `name` is the title the app shows; `title` is the opening message, which
    // is what the app falls back to as well.
    sqlite3_stmt *st = NULL;
    NSString *out = nil;
    if (sqlite3_prepare_v2(db, "SELECT name, title FROM threads WHERE id = ?", -1,
                           &st, NULL) == SQLITE_OK) {
        sqlite3_bind_text(st, 1, thread.UTF8String, -1, SQLITE_TRANSIENT);
        if (sqlite3_step(st) == SQLITE_ROW) {
            const char *name = (const char *)sqlite3_column_text(st, 0);
            const char *title = (const char *)sqlite3_column_text(st, 1);
            if (name && *name) out = @(name);
            else if (title && *title) {
                NSString *first = [[@(title) componentsSeparatedByCharactersInSet:
                                    NSCharacterSet.newlineCharacterSet] firstObject];
                first = [first stringByTrimmingCharactersInSet:
                         NSCharacterSet.whitespaceCharacterSet];
                if (first.length > 40) first = [[first substringToIndex:40]
                                                stringByAppendingString:@"…"];
                out = first.length ? first : nil;
            }
        }
        sqlite3_finalize(st);
    }
    sqlite3_close(db);
    return out;
}

// Desktop Codex can keep notify in a long-lived process. Read the latest
// projected turn instead of depending on a completion callback.
static int CodexScan(NSString *dir) {
    NSString *path = CodexDB();
    if (!path) return 0;
    NSString *root = path.stringByDeletingLastPathComponent;
    NSString *history = [root stringByAppendingPathComponent:@"thread_history_1.sqlite"];
    sqlite3 *db = OpenReadOnly(path), *turns = OpenReadOnly(history);
    sqlite3_stmt *threads = NULL, *last = NULL;
    if (!db || !turns) goto cleanup;
    if (sqlite3_prepare_v2(db,
        "SELECT id,rollout_path,cwd,updated_at FROM threads WHERE archived=0 "
        "AND updated_at >= unixepoch()-43200 AND source NOT LIKE '%subagent%'",
        -1, &threads, NULL) != SQLITE_OK ||
        sqlite3_prepare_v2(turns,
        "SELECT turn_id,status,started_at,completed_at FROM thread_turns "
        "WHERE thread_id=? ORDER BY rollout_ordinal DESC LIMIT 1",
        -1, &last, NULL) != SQLITE_OK) goto cleanup;
    {
        NSTimeInterval now = NSDate.date.timeIntervalSince1970;
        NSString *cache = [dir.stringByDeletingLastPathComponent stringByAppendingPathComponent:@"codex-seen.plist"];
        NSDictionary *seen = [NSDictionary dictionaryWithContentsOfFile:cache] ?: @{};
        NSMutableDictionary *next = [seen mutableCopy];
        int rc;
        while ((rc = sqlite3_step(threads)) == SQLITE_ROW) {
            NSString *sid = @((const char *)sqlite3_column_text(threads, 0));
            NSString *rollout = @((const char *)sqlite3_column_text(threads, 1));
            NSString *cwd = @((const char *)sqlite3_column_text(threads, 2));
            double touched = sqlite3_column_double(threads, 3);
            // A resumed chat can use <public id>_<execution id>.jsonl.
            // Only the execution id indexes history. Deep links need the public id.
            NSString *stem = rollout.lastPathComponent.stringByDeletingPathExtension;
            NSString *key = stem.length >= 36 ? [stem substringFromIndex:stem.length-36] : sid;
            if (![[NSUUID alloc] initWithUUIDString:key]) key = sid;
            sqlite3_reset(last);
            sqlite3_bind_text(last, 1, key.UTF8String, -1, SQLITE_TRANSIENT);
            if (sqlite3_step(last) != SQLITE_ROW) continue;
            NSString *turn = @((const char *)sqlite3_column_text(last, 0));
            NSString *status = @((const char *)sqlite3_column_text(last, 1));
            BOOL active = [status isEqual:@"inProgress"];
            double started = sqlite3_column_double(last, 2);
            double ended = sqlite3_column_double(last, 3);
            double updated = active ? MAX(started,touched) : ended;
            NSString *file = [dir stringByAppendingPathComponent:
                [NSString stringWithFormat:@"codex-%@.json", Slug(sid)]];
            NSDictionary *prev = DecodeJSON([NSData dataWithContentsOfFile:file]);
            NSString *stamp = [turn stringByAppendingFormat:@"/%@",status];
            // Closing a light hides it until the next turn or status transition.
            if (!prev.count && [seen[sid] isEqual:stamp]) continue;
            if ([status isEqual:@"interrupted"]) {
                if ([prev[@"codexTurn"] isEqual:turn])
                    [NSFileManager.defaultManager removeItemAtPath:file error:NULL];
                continue;
            }
            NSString *state = active ? @"running" : [status isEqual:@"completed"] ? @"done"
                : [status isEqual:@"failed"] ? @"error" : nil;
            if (!state || updated <= 0 || (!prev.count && now-updated > kStaleAfter)) continue;
            if ([prev[@"updated"] doubleValue] > updated && ![prev[@"codexTurn"] isEqual:turn]) continue;
            next[sid] = stamp;
            if ([prev[@"codexTurn"] isEqual:turn] && [prev[@"state"] isEqual:state] &&
                [prev[@"updated"] doubleValue] == updated) continue;
            if (Rootless(cwd)) cwd = @"";
            WriteRecord(dir, file, @{
                @"agent":@"codex", @"session":sid, @"codexTurn":turn, @"state":state,
                @"event":status, @"turn":active ? @"active" : @"ended",
                @"cwd":cwd, @"project":cwd.length ? cwd.lastPathComponent : NoProject(),
                @"title":CodexThreadName(sid) ?: @"", @"detail":@"",
                @"updated":@(updated), @"since":@(active ? started : ended)
            });
        }
        if (rc == SQLITE_DONE && ![next isEqual:seen]) [next writeToFile:cache atomically:YES];
    }
cleanup:
    sqlite3_finalize(threads);
    sqlite3_finalize(last);
    if (db) sqlite3_close(db);
    if (turns) sqlite3_close(turns);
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
    if ([cmd isEqualToString:@"codex"]) return CodexScan(dir);
    if ([cmd isEqualToString:@"poll"]) { CodexScan(dir); return CursorScan(dir); }
    if ([cmd isEqualToString:@"cursor"]) return CursorScan(dir);
    if ([cmd isEqualToString:@"serve"]) return ServeCommand(opt);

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
                   [(alias ?: DefaultName(r)) UTF8String]);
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

    // Codex's notify has no session_id; it names the thread instead, which is
    // the same thing — one light per conversation, not per directory.
    NSString *session = opt[@"session"] ?: StringAt(payload, @"session_id")
                        ?: StringAt(payload, @"thread-id") ?: StringAt(payload, @"thread_id")
                        ?: NSProcessInfo.processInfo.environment[@"TL_SESSION"]
                        ?: [NSString stringWithFormat:@"%@-%@", cwd.lastPathComponent, ShortHash(cwd)];

    NSString *file = [dir stringByAppendingPathComponent:
                      [NSString stringWithFormat:@"%@-%@.json", Slug(agent), Slug(session)]];

    // Named after the directory it runs in, except when there isn't one worth
    // naming. The blank cwd is deliberate: it disables "Reveal in Finder" for
    // this row rather than opening the config directory.
    NSString *project = cwd.lastPathComponent ?: @"?";
    if (Rootless(cwd)) { cwd = @""; project = NoProject(); }

    // One line in the log per hidden session, not one per hook: enough to answer
    // "why has this got no light" without drowning everything else out.
    if ([agent isEqualToString:@"claude"] && Headless()) {
        [fm removeItemAtPath:file error:NULL];
        if ([event isEqualToString:@"SessionStart"])
            AppendLog([NSString stringWithFormat:@"%@ %@ %@ -> hidden (claude -p)",
                       agent, project, event]);
        return 0;
    }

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
    // A question is a red light the moment it is asked; your answer is the
    // PostToolUse that turns it green again.
    BOOL asking = [event isEqualToString:@"PreToolUse"] && AsksYou(payload[@"tool_name"]);
    if (asking) state = @"waiting";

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
    if (asking && Asked(payload)) detail = Asked(payload);
    if (detail.length > 60) detail = [[detail substringToIndex:60] stringByAppendingString:@"…"];

    // The window's own name, read on every hook: the desktop app only titles a
    // session a turn in, and you can rename it at any time. A hook that finds
    // none keeps what the record had — a tail with no title line in it is the
    // usual case, not a rename to nothing. An empty string, once written, means
    // "looked, found nothing", so a titleless session is not re-read in full
    // on every hook.
    NSString *was = [prev[@"title"] isKindOfClass:NSString.class] ? prev[@"title"] : nil;
    NSString *title = [agent isEqualToString:@"codex"]
        ? CodexThreadName(StringAt(payload, @"thread-id") ?: StringAt(payload, @"thread_id"))
        : TranscriptTitle(StringAt(payload, @"transcript_path"), was == nil);
    if (!title) title = was ?: @"";

    NSDictionary *record = @{
        @"agent": agent, @"session": session, @"state": state, @"event": event,
        @"turn": turn,
        @"cwd": cwd, @"project": project, @"title": title, @"detail": detail,
        @"updated": @(now), @"since": @(since),
    };
    AppendLog([NSString stringWithFormat:@"%@ %@ %@ -> %@",
               agent, project, event.length ? event : @"(none)", state]);

    WriteRecord(dir, file, record);
    return 0;
}}
