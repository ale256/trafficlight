// See serve.h.
//
// Shape of the thing: one process, one select() loop, no threads. Browsers hold
// open a GET /events and get a frame a second; everything else is a short
// request that is answered and closed. A frame a second rather than one per
// change because the rows show a clock, and because a stream that says nothing
// is indistinguishable from a stream that has died.
//
// Which is the rule this whole file is built around: the page must never show a
// colour it cannot still vouch for. It greys out after three seconds of silence
// instead of leaving the last frame on screen looking live — the same instinct
// as the 15-minute stale rule, and it matters more here, because a phone on a
// stand across the room has no other way of telling you it stopped listening.

#import "serve.h"

#import <CoreImage/CoreImage.h>
#import <arpa/inet.h>
#import <errno.h>
#import <fcntl.h>
#import <ifaddrs.h>
#import <net/if.h>
#import <netinet/in.h>
#import <netinet/tcp.h>
#import <sys/socket.h>
#import <unistd.h>

#import "session.h"

static const int kDefaultPort = 8787;

// ---------------------------------------------------------------- the page

// Inlined rather than installed: one binary, nothing to keep in sync on disk,
// and no second path that has to exist for the light to work. Single quotes
// throughout so none of it needs escaping here.
static const char kPage[] =
"<!doctype html>\n"
"<meta charset='utf-8'>\n"
"<meta name='viewport' content='width=device-width,initial-scale=1,viewport-fit=cover'>\n"
"<meta name='apple-mobile-web-app-capable' content='yes'>\n"
"<meta name='apple-mobile-web-app-status-bar-style' content='black'>\n"
"<meta name='theme-color' content='#000000'>\n"
"<title>TrafficLight</title>\n"
"<style>\n"
"*{box-sizing:border-box;-webkit-tap-highlight-color:transparent}\n"
"html{background:#000}\n"
"html,body{margin:0;height:100%;color:#fff;overscroll-behavior:none;\n"
"  font:500 17px/1.3 -apple-system,BlinkMacSystemFont,system-ui,sans-serif;\n"
"  -webkit-user-select:none;user-select:none}\n"
"body{display:flex;flex-direction:column;transition:opacity .2s;\n"
"  padding:env(safe-area-inset-top) env(safe-area-inset-right) env(safe-area-inset-bottom) env(safe-area-inset-left)}\n"
"#head{display:flex;align-items:center;gap:14px;padding:20px 20px 14px;min-height:70px}\n"
"#dots{display:flex;flex-wrap:wrap;gap:11px;flex:1}\n"
"#dots i{width:24px;height:24px;border-radius:50%;display:block}\n"
"#note{font-size:13px;color:#8e8e93;white-space:nowrap}\n"
"#list{flex:1;overflow-y:auto;padding:0 12px 24px}\n"
"#empty{color:#48484a;text-align:center;padding:56px 0;font-size:15px}\n"
".row{display:flex;align-items:center;gap:14px;padding:15px 8px;border-top:1px solid #1c1c1e}\n"
".row .dot{width:19px;height:19px;border-radius:50%;flex:none}\n"
".who{flex:1;min-width:0}\n"
".name{font-weight:600;overflow:hidden;text-overflow:ellipsis;white-space:nowrap}\n"
".what{font-size:13px;color:#8e8e93;margin-top:3px;overflow:hidden;text-overflow:ellipsis;white-space:nowrap}\n"
".age{font-size:13px;color:#8e8e93;font-variant-numeric:tabular-nums}\n"
".x{flex:none;width:36px;height:36px;border:0;border-radius:50%;background:#1c1c1e;color:#8e8e93;font-size:15px}\n"
".quiet{opacity:.45}\n"
".c-waiting{background:#ff453a}.c-error{background:#bf5af0}.c-done{background:#ffd60a}\n"
".c-running{background:#30d158}.c-idle{background:#8e8e93}.c-stale{background:#48484a}\n"
".blink{animation:blink 1s steps(1,end) infinite}\n"
"@keyframes blink{50%{opacity:.12}}\n"
"body.off #list,body.off #dots{filter:grayscale(1);opacity:.18}\n"
"body.off #note{color:#ff453a}\n"
"</style>\n"
"<div id='head'><div id='dots'></div><div id='note'></div></div>\n"
"<div id='list'></div>\n"
"<script>\n"
"var qs=new URLSearchParams(location.search);\n"
"var tok=qs.get('t')||localStorage.tlToken||'';\n"
"if(qs.get('t'))localStorage.tlToken=tok;\n"
"var LABEL={waiting:'waiting on you',error:'error',done:'just finished',\n"
"           running:'working',idle:'idle',stale:'lost'};\n"
"var BUSY=['waiting','error','done','running'];\n"
"var last=0,es=null,frame=null;\n"
"function age(s){s=Math.max(0,s|0);\n"
"  return s<60?s+'s':s<3600?((s/60)|0)+'m':(s/3600).toFixed(1)+'h';}\n"
// The same six seconds the menu bar blinks for: a finish is news for a moment,
// then it is just a fact.
"function fresh(s){return s.state==='done'&&s.held<6;}\n"
"function row(s){\n"
"  var d=document.createElement('div');\n"
"  d.className='row'+(BUSY.indexOf(s.state)<0?' quiet':'');\n"
"  var dot=document.createElement('div');\n"
"  dot.className='dot c-'+s.state+(fresh(s)?' blink':'');\n"
"  var who=document.createElement('div');who.className='who';\n"
"  var n=document.createElement('div');n.className='name';n.textContent=s.name;\n"
"  var w=document.createElement('div');w.className='what';\n"
"  w.textContent=(LABEL[s.state]||s.state)+(s.detail?' \\u00b7 '+s.detail:'');\n"
"  who.appendChild(n);who.appendChild(w);\n"
"  var a=document.createElement('div');a.className='age';a.textContent=age(s.held);\n"
"  var x=document.createElement('button');x.className='x';x.textContent='\\u2715';\n"
"  x.onclick=function(){d.style.opacity=.15;\n"
"    fetch('dismiss?t='+encodeURIComponent(tok)+'&id='+encodeURIComponent(s.id),\n"
"          {method:'POST'});};\n"
"  d.appendChild(dot);d.appendChild(who);d.appendChild(a);d.appendChild(x);\n"
"  return d;}\n"
"function render(f){\n"
"  frame=f;\n"
"  var dots=document.getElementById('dots'),list=document.getElementById('list');\n"
"  dots.textContent='';list.textContent='';\n"
"  var busy=f.sessions.filter(function(s){return BUSY.indexOf(s.state)>=0;});\n"
"  busy.forEach(function(s){var i=document.createElement('i');\n"
"    i.className='c-'+s.state+(fresh(s)?' blink':'');dots.appendChild(i);});\n"
"  if(!f.sessions.length){var e=document.createElement('div');\n"
"    e.id='empty';e.textContent='no lights';list.appendChild(e);}\n"
"  f.sessions.forEach(function(s){list.appendChild(row(s));});\n"
"  document.getElementById('note').textContent=\n"
"    busy.length?busy.length+' live':'all quiet';}\n"
"function connect(){if(es)es.close();\n"
"  es=new EventSource('events?t='+encodeURIComponent(tok));\n"
"  es.onmessage=function(e){last=Date.now();render(JSON.parse(e.data));};}\n"
// Silence is the only thing this page cannot render honestly, so it is checked
// twice a second and shown for what it is.
"setInterval(function(){\n"
"  var off=Date.now()-last>3000;\n"
"  document.body.classList.toggle('off',off);\n"
"  if(off){document.getElementById('note').textContent='disconnected';\n"
"    if(Date.now()-last>6000)connect();}},500);\n"
"var wl=null;\n"
"function wake(){if(!navigator.wakeLock)return;\n"
"  navigator.wakeLock.request('screen').then(function(l){wl=l;\n"
"    l.addEventListener('release',function(){wl=null;});},function(){});}\n"
"document.addEventListener('visibilitychange',function(){\n"
"  if(document.visibilityState==='visible'){connect();wake();}});\n"
// Three steps rather than a slider: this is a light on a desk, and the only
// question it ever gets asked at midnight is 'less'.
"var levels=[1,.5,.18],dim=+(localStorage.tlDim||0);\n"
"function applyDim(){document.body.style.opacity=levels[dim];}\n"
"document.getElementById('head').onclick=function(){\n"
"  dim=(dim+1)%levels.length;localStorage.tlDim=dim;applyDim();wake();};\n"
"applyDim();connect();wake();\n"
"</script>\n";

// ---------------------------------------------------------------- frames

static NSData *FrameJSON(void) {
    NSMutableArray *rows = [NSMutableArray array];
    for (NSDictionary *s in ReadSessions()) {
        [rows addObject:@{
            @"id":      s[@"id"] ?: @"",
            @"name":    DisplayName(s),
            @"agent":   s[@"agent"] ?: @"",
            @"state":   s[@"effective"] ?: @"idle",
            @"detail":  s[@"detail"] ?: @"",
            @"held":    @([s[@"held"] doubleValue]),
        }];
    }
    NSDictionary *frame = @{@"sessions": rows};
    return [NSJSONSerialization dataWithJSONObject:frame options:0 error:NULL];
}

// ---------------------------------------------------------------- sockets

static BOOL SendAll(int fd, const void *buf, size_t len) {
    const char *p = buf;
    while (len) {
        ssize_t n = send(fd, p, len, 0);
        if (n > 0) { p += n; len -= n; continue; }
        if (n < 0 && (errno == EINTR || errno == EAGAIN)) continue;
        return NO;
    }
    return YES;
}

static void SendResponse(int fd, const char *status, const char *type, NSData *body) {
    NSString *head = [NSString stringWithFormat:
        @"HTTP/1.1 %s\r\nContent-Type: %s\r\nContent-Length: %lu\r\n"
         "Cache-Control: no-store\r\nConnection: close\r\n\r\n",
        status, type, (unsigned long)body.length];
    NSData *h = [head dataUsingEncoding:NSUTF8StringEncoding];
    if (SendAll(fd, h.bytes, h.length)) SendAll(fd, body.bytes, body.length);
}

static int MakeListener(int port) {
    int fd = socket(AF_INET, SOCK_STREAM, 0);
    if (fd < 0) return -1;
    int yes = 1;
    setsockopt(fd, SOL_SOCKET, SO_REUSEADDR, &yes, sizeof(yes));
    struct sockaddr_in addr = {0};
    addr.sin_family = AF_INET;
    addr.sin_addr.s_addr = htonl(INADDR_ANY);
    addr.sin_port = htons((uint16_t)port);
    if (bind(fd, (struct sockaddr *)&addr, sizeof(addr)) < 0 || listen(fd, 16) < 0) {
        close(fd);
        return -1;
    }
    return fd;
}

// The address to actually type into the phone. The .local name is the one worth
// printing — it survives the router handing out a different lease tomorrow —
// but not every network resolves it, so the numeric one goes underneath.
static NSString *LANAddress(void) {
    struct ifaddrs *list = NULL;
    if (getifaddrs(&list) != 0) return nil;
    NSString *best = nil;
    for (struct ifaddrs *ifa = list; ifa; ifa = ifa->ifa_next) {
        if (!ifa->ifa_addr || ifa->ifa_addr->sa_family != AF_INET) continue;
        if (!(ifa->ifa_flags & IFF_UP) || (ifa->ifa_flags & IFF_LOOPBACK)) continue;
        char buf[INET_ADDRSTRLEN] = {0};
        struct sockaddr_in *in = (struct sockaddr_in *)ifa->ifa_addr;
        if (!inet_ntop(AF_INET, &in->sin_addr, buf, sizeof(buf))) continue;
        NSString *ip = @(buf);
        if ([ip hasPrefix:@"169.254."]) continue;          // self-assigned, useless
        // en0 is Wi-Fi on every Mac that has it; anything else is a fallback.
        if (strcmp(ifa->ifa_name, "en0") == 0) { best = ip; break; }
        if (!best) best = ip;
    }
    freeifaddrs(list);
    return best;
}

// ---------------------------------------------------------------- the token

// One shared secret, kept beside the state it guards. It exists because this is
// the only door TrafficLight ever opens: anything else on the network can reach
// the port, and the lights say what you are working on and where.
static NSString *TokenPath(void) {
    return [[StateDir() stringByDeletingLastPathComponent]
            stringByAppendingPathComponent:@"serve-token"];
}

static NSString *Token(NSDictionary *opt) {
    NSString *given = opt[@"token"] ?: NSProcessInfo.processInfo.environment[@"TL_SERVE_TOKEN"];
    if (given.length && ![given isEqualToString:@"true"]) return given;

    NSString *path = TokenPath();
    NSString *saved = [[NSString stringWithContentsOfFile:path encoding:NSUTF8StringEncoding
                                                    error:NULL]
                       stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
    if (saved.length) return saved;

    NSMutableString *fresh = [NSMutableString string];
    for (int i = 0; i < 16; i++) [fresh appendFormat:@"%x", arc4random_uniform(16)];
    [NSFileManager.defaultManager createDirectoryAtPath:path.stringByDeletingLastPathComponent
                            withIntermediateDirectories:YES attributes:nil error:NULL];
    [fresh writeToFile:path atomically:YES encoding:NSUTF8StringEncoding error:NULL];
    [NSFileManager.defaultManager setAttributes:@{NSFilePosixPermissions: @0600}
                                   ofItemAtPath:path error:NULL];
    return fresh;
}

// ---------------------------------------------------------------- the QR

// Typing a URL with a sixteen-character token into a phone is the kind of
// friction that gets a good idea abandoned on the first evening. Point the
// camera at the terminal instead.
static void PrintQR(NSString *url) {
    CIFilter *gen = [CIFilter filterWithName:@"CIQRCodeGenerator"];
    if (!gen) return;
    [gen setValue:[url dataUsingEncoding:NSISOLatin1StringEncoding] forKey:@"inputMessage"];
    [gen setValue:@"L" forKey:@"inputCorrectionLevel"];
    CIImage *out = gen.outputImage;
    if (!out) return;

    size_t w = (size_t)CGRectGetWidth(out.extent), h = (size_t)CGRectGetHeight(out.extent);
    if (!w || !h) return;
    CIContext *ctx = [CIContext contextWithOptions:@{kCIContextUseSoftwareRenderer: @YES}];
    CGImageRef cg = [ctx createCGImage:out fromRect:out.extent];
    if (!cg) return;

    uint8_t *px = calloc(w * h, 1);
    CGColorSpaceRef gray = CGColorSpaceCreateDeviceGray();
    CGContextRef bmp = CGBitmapContextCreate(px, w, h, 8, w, gray, kCGImageAlphaNone);
    CGContextDrawImage(bmp, CGRectMake(0, 0, w, h), cg);
    CGContextRelease(bmp);
    CGColorSpaceRelease(gray);
    CGImageRelease(cg);

    // Two modules of quiet zone on top of whatever the generator left, black on
    // an explicit white background so it scans whatever colours the terminal
    // happens to use. Half-blocks put two module rows in one character row.
    const int pad = 2;
    int rows = (int)h + pad * 2, cols = (int)w + pad * 2;
    NSMutableString *art = [NSMutableString string];
    for (int y = 0; y < rows; y += 2) {
        [art appendString:@"\x1b[107;30m"];
        for (int x = 0; x < cols; x++) {
            int mx = x - pad;
            BOOL top = NO, bot = NO;
            for (int half = 0; half < 2; half++) {
                int my = y + half - pad;
                if (mx < 0 || my < 0 || mx >= (int)w || my >= (int)h) continue;
                // The bitmap is bottom-up; the QR is symmetric in neither axis.
                BOOL dark = px[(h - 1 - my) * w + mx] < 128;
                if (half == 0) top = dark; else bot = dark;
            }
            [art appendString:top && bot ? @"\u2588" : top ? @"\u2580" : bot ? @"\u2584" : @" "];
        }
        [art appendString:@"\x1b[0m\n"];
    }
    free(px);
    printf("%s", art.UTF8String);
}

// ---------------------------------------------------------------- requests

static NSDictionary *ParseQuery(NSString *query) {
    NSMutableDictionary *out = [NSMutableDictionary dictionary];
    for (NSString *pair in [query componentsSeparatedByString:@"&"]) {
        NSRange eq = [pair rangeOfString:@"="];
        if (eq.location == NSNotFound) continue;
        NSString *k = [pair substringToIndex:eq.location];
        NSString *v = [[pair substringFromIndex:eq.location + 1] stringByRemovingPercentEncoding];
        if (k.length && v) out[k] = v;
    }
    return out;
}

// A light is dismissed by deleting its state file — the same thing the menu bar
// does, and with the same meaning: a session that is still alive lights up again
// on its next hook. The id is never turned into a path directly. It is matched
// against the records we just read, so nothing a request says can name a file
// outside the directory.
static BOOL DismissLight(NSString *identifier) {
    if (!identifier.length) return NO;
    for (NSDictionary *s in ReadSessions()) {
        if (![s[@"id"] isEqualToString:identifier]) continue;
        return [NSFileManager.defaultManager removeItemAtPath:s[@"path"] error:NULL];
    }
    return NO;
}

// Returns YES if the caller should hold on to the socket as an event stream.
static BOOL HandleRequest(int fd, NSString *request, NSString *token) {
    NSArray *lines = [request componentsSeparatedByString:@"\r\n"];
    NSArray *parts = [lines.firstObject componentsSeparatedByString:@" "];
    if (parts.count < 2) return NO;
    NSString *method = parts[0], *target = parts[1];

    NSRange q = [target rangeOfString:@"?"];
    NSString *path = q.location == NSNotFound ? target : [target substringToIndex:q.location];
    NSDictionary *query = q.location == NSNotFound ? @{}
                        : ParseQuery([target substringFromIndex:q.location + 1]);

    if (![query[@"t"] isEqualToString:token]) {
        SendResponse(fd, "401 Unauthorized", "text/plain; charset=utf-8",
                     [@"bad token\n" dataUsingEncoding:NSUTF8StringEncoding]);
        return NO;
    }

    if ([path isEqualToString:@"/"] && [method isEqualToString:@"GET"]) {
        SendResponse(fd, "200 OK", "text/html; charset=utf-8",
                     [NSData dataWithBytes:kPage length:sizeof(kPage) - 1]);
        return NO;
    }

    // The same frame the stream sends, for curl and for the tests.
    if ([path isEqualToString:@"/state"] && [method isEqualToString:@"GET"]) {
        SendResponse(fd, "200 OK", "application/json", FrameJSON());
        return NO;
    }

    if ([path isEqualToString:@"/dismiss"] && [method isEqualToString:@"POST"]) {
        BOOL gone = DismissLight(query[@"id"]);
        SendResponse(fd, gone ? "200 OK" : "404 Not Found", "text/plain; charset=utf-8",
                     [(gone ? @"gone\n" : @"no such light\n")
                      dataUsingEncoding:NSUTF8StringEncoding]);
        return NO;
    }

    if ([path isEqualToString:@"/events"] && [method isEqualToString:@"GET"]) {
        const char *head =
            "HTTP/1.1 200 OK\r\nContent-Type: text/event-stream\r\n"
            "Cache-Control: no-store\r\nConnection: keep-alive\r\n\r\n"
            "retry: 1000\n\n";
        if (!SendAll(fd, head, strlen(head))) return NO;
        return YES;
    }

    SendResponse(fd, "404 Not Found", "text/plain; charset=utf-8",
                 [@"no\n" dataUsingEncoding:NSUTF8StringEncoding]);
    return NO;
}

static NSString *ReadRequest(int fd) {
    struct timeval timeout = {.tv_sec = 3};
    setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &timeout, sizeof(timeout));

    NSMutableData *buf = [NSMutableData data];
    char chunk[2048];
    while (buf.length < 16 * 1024) {
        ssize_t n = recv(fd, chunk, sizeof(chunk), 0);
        if (n <= 0) break;
        [buf appendBytes:chunk length:n];
        NSString *so_far = [[NSString alloc] initWithData:buf encoding:NSUTF8StringEncoding];
        if ([so_far rangeOfString:@"\r\n\r\n"].location != NSNotFound) return so_far;
    }
    return [[NSString alloc] initWithData:buf encoding:NSUTF8StringEncoding];
}

// ---------------------------------------------------------------- the loop

int ServeCommand(NSDictionary *opt) {
    // A phone that walks out of Wi-Fi range leaves a half-open socket behind.
    // Writing to it must return an error, not kill the server.
    signal(SIGPIPE, SIG_IGN);

    int port = opt[@"port"] ? [opt[@"port"] intValue] : kDefaultPort;
    int listener = MakeListener(port);
    if (listener < 0) {
        fprintf(stderr, "tl serve: cannot listen on port %d: %s\n", port, strerror(errno));
        return 1;
    }

    NSString *token = Token(opt);
    NSString *host = NSProcessInfo.processInfo.hostName ?: @"localhost";
    NSString *url = [NSString stringWithFormat:@"http://%@:%d/?t=%@", host, port, token];
    NSString *ip = LANAddress();

    if (!opt[@"no-qr"]) { printf("\n"); PrintQR(ip ? [NSString stringWithFormat:
        @"http://%@:%d/?t=%@", ip, port, token] : url); }
    printf("\n  %s\n", url.UTF8String);
    if (ip) printf("  http://%s:%d/?t=%s\n", ip.UTF8String, port, token.UTF8String);
    printf("\n  Scan it, then Share \u203a Add to Home Screen for a full-screen light.\n"
           "  Anything on this network that has the link can see your lights.\n"
           "  Ctrl-C to stop.\n\n");
    fflush(stdout);

    NSMutableIndexSet *streams = [NSMutableIndexSet indexSet];
    NSTimeInterval nextFrame = 0;

    while (YES) { @autoreleasepool {
        fd_set readable;
        FD_ZERO(&readable);
        FD_SET(listener, &readable);
        int high = listener;
        for (NSUInteger fd = streams.firstIndex; fd != NSNotFound; fd = [streams indexGreaterThanIndex:fd]) {
            FD_SET((int)fd, &readable);
            if ((int)fd > high) high = (int)fd;
        }

        struct timeval wait = {.tv_usec = 200 * 1000};
        if (select(high + 1, &readable, NULL, NULL, &wait) < 0 && errno != EINTR) break;

        if (FD_ISSET(listener, &readable)) {
            int fd = accept(listener, NULL, NULL);
            if (fd >= 0) {
                NSString *request = ReadRequest(fd);
                if (request.length && HandleRequest(fd, request, token)) {
                    [streams addIndex:(NSUInteger)fd];
                    nextFrame = 0;              // first frame immediately
                } else {
                    close(fd);
                }
            }
        }

        // A reader that sends anything at all has gone away: EventSource never
        // speaks after the request, so a readable stream is a closed one.
        NSMutableIndexSet *dead = [NSMutableIndexSet indexSet];
        for (NSUInteger fd = streams.firstIndex; fd != NSNotFound; fd = [streams indexGreaterThanIndex:fd]) {
            if (!FD_ISSET((int)fd, &readable)) continue;
            char sink[512];
            if (recv((int)fd, sink, sizeof(sink), 0) <= 0) [dead addIndex:fd];
        }

        NSTimeInterval now = [NSDate date].timeIntervalSince1970;
        if (streams.count && now >= nextFrame) {
            nextFrame = now + 1;
            NSMutableData *msg = [NSMutableData dataWithBytes:"data: " length:6];
            [msg appendData:FrameJSON()];
            [msg appendBytes:"\n\n" length:2];
            for (NSUInteger fd = streams.firstIndex; fd != NSNotFound; fd = [streams indexGreaterThanIndex:fd])
                if (!SendAll((int)fd, msg.bytes, msg.length)) [dead addIndex:fd];
        }

        for (NSUInteger fd = dead.firstIndex; fd != NSNotFound; fd = [dead indexGreaterThanIndex:fd])
            close((int)fd);
        [streams removeIndexes:dead];
    }}

    close(listener);
    return 0;
}
