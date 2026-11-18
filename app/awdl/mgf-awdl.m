// MacGameFix AWDL service. Narrow, authenticated, expiring suppression only.
// Interface flag approach follows AWDL Manager / AWDLControl; see NOTICE.md.
#import <Foundation/Foundation.h>
#import <Security/Security.h>
#import <SystemConfiguration/SystemConfiguration.h>
#import <sys/socket.h>
#import <sys/un.h>
#import <sys/stat.h>
#import <sys/ioctl.h>
#import <sys/poll.h>
#import <net/if.h>
#import <net/route.h>
#import <unistd.h>
#import <signal.h>
#import <errno.h>
#import <mach/mach_time.h>

static NSString *label = @"io.github.macgamefix.awdl";
static NSString *binary = @"/Library/PrivilegedHelperTools/io.github.macgamefix.awdl";
static NSString *plist = @"/Library/LaunchDaemons/io.github.macgamefix.awdl.plist";
static NSString *requirementPath = @"/Library/PrivilegedHelperTools/io.github.macgamefix.awdl.requirement";
static const char *socketPath = "/var/run/io.github.macgamefix.awdl.socket";
static NSString *marker = @"/var/db/io.github.macgamefix.awdl.suppressed";
static volatile sig_atomic_t stopping;
static void stop(int sig) { (void)sig; stopping = 1; }
static double now(void) {
    // Continuous time includes sleep, so an old pre-sleep lease cannot revive on wake.
    static mach_timebase_info_data_t scale;
    if (!scale.denom) mach_timebase_info(&scale);
    return (double)mach_continuous_time() * scale.numer / scale.denom / 1e9;
}
static int setInterface(int fd, BOOL up, BOOL *isUp) {
    struct ifreq request = {0}; strlcpy(request.ifr_name, "awdl0", sizeof(request.ifr_name));
    if (ioctl(fd, SIOCGIFFLAGS, &request) < 0) return errno;
    BOOL current = (request.ifr_flags & IFF_UP) != 0;
    if (isUp) *isUp = current;
    if (current == up) return 0;
    if (up) request.ifr_flags |= IFF_UP; else request.ifr_flags &= ~IFF_UP;
    if (ioctl(fd, SIOCSIFFLAGS, &request) < 0) return errno;
    if (isUp) *isUp = up;
    return 0;
}
static int launch(NSArray<NSString *> *arguments) {
    NSTask *task = [NSTask new]; task.executableURL = [NSURL fileURLWithPath:@"/bin/launchctl"];
    task.arguments = arguments;
    NSError *error = nil;
    if (![task launchAndReturnError:&error]) return 1;
    [task waitUntilExit]; return task.terminationStatus;
}
static BOOL writeRoot(NSData *data, NSString *path, mode_t mode) {
    NSError *error = nil;
    if (![data writeToFile:path options:NSDataWritingAtomic error:&error]) { NSLog(@"%@", error); return NO; }
    return chown(path.fileSystemRepresentation, 0, 0) == 0 && chmod(path.fileSystemRepresentation, mode) == 0;
}
static int install(NSString *source, NSString *client) {
    SecStaticCodeRef code = NULL; SecRequirementRef requirement = NULL; CFStringRef text = NULL;
    if (SecStaticCodeCreateWithPath((__bridge CFURLRef)[NSURL fileURLWithPath:client], 0, &code) != errSecSuccess
        || SecStaticCodeCheckValidity(code, kSecCSStrictValidate, NULL) != errSecSuccess
        || SecCodeCopyDesignatedRequirement((SecCodeRef)code, 0, &requirement) != errSecSuccess
        || SecRequirementCopyString(requirement, 0, &text) != errSecSuccess) {
        NSLog(@"Cannot pin the MacGameFix client signature"); return 1;
    }
    NSData *requirementData = [(__bridge NSString *)text dataUsingEncoding:NSUTF8StringEncoding];
    CFRelease(text); CFRelease(requirement); CFRelease(code);
    NSFileManager *fm = NSFileManager.defaultManager;
    [fm createDirectoryAtPath:binary.stringByDeletingLastPathComponent withIntermediateDirectories:YES attributes:nil error:nil];
    launch(@[@"bootout", @"system", plist]);
    NSData *payload = [NSData dataWithContentsOfFile:source];
    if (!payload || !writeRoot(payload, binary, 0755) || !writeRoot(requirementData, requirementPath, 0644)) return 1;
    NSDictionary *job = @{@"Label": label, @"ProgramArguments": @[binary], @"RunAtLoad": @YES,
                          @"KeepAlive": @YES, @"ThrottleInterval": @3,
                          @"StandardErrorPath": @"/var/log/io.github.macgamefix.awdl.log"};
    NSData *data = [NSPropertyListSerialization dataWithPropertyList:job format:NSPropertyListXMLFormat_v1_0 options:0 error:nil];
    if (!writeRoot(data, plist, 0644)) return 1;
    return launch(@[@"bootstrap", @"system", plist]);
}
static BOOL authorized(int fd, SecRequirementRef requirement, uid_t *uid) {
    audit_token_t token; socklen_t length = sizeof(token);
    if (getsockopt(fd, SOL_LOCAL, LOCAL_PEERTOKEN, &token, &length) != 0 || length != sizeof(token)) return NO;
    uid_t peer; gid_t group;
    if (getpeereid(fd, &peer, &group) != 0 || peer == 0) return NO;
    uid_t console = 0; CFStringRef user = SCDynamicStoreCopyConsoleUser(NULL, &console, NULL);
    if (user) CFRelease(user);
    if (peer != console) return NO;
    NSData *audit = [NSData dataWithBytes:&token length:sizeof(token)];
    SecCodeRef code = NULL;
    OSStatus result = SecCodeCopyGuestWithAttributes(NULL, (__bridge CFDictionaryRef)@{(__bridge NSString *)kSecGuestAttributeAudit: audit}, 0, &code);
    if (result == errSecSuccess) { result = SecCodeCheckValidity(code, kSecCSStrictValidate, requirement); CFRelease(code); }
    *uid = peer; return result == errSecSuccess;
}
int main(int argc, const char **argv) { @autoreleasepool {
    if (argc == 2 && !strcmp(argv[1], "--version")) { puts("1"); return 0; }
    if (geteuid() != 0) { fputs("Administrator authorization required.\n", stderr); return 1; }
    if (argc == 3 && !strcmp(argv[1], "--install")) return install(@(argv[0]), @(argv[2]));
    if (argc != 1) return 1;
    signal(SIGTERM, stop); signal(SIGINT, stop); signal(SIGPIPE, SIG_IGN);
    int control = socket(AF_INET, SOCK_DGRAM, 0);
    if (control < 0) return 1;
    NSFileManager *fm = NSFileManager.defaultManager;
    if ([fm fileExistsAtPath:marker]) {
        if (setInterface(control, YES, NULL) != 0) return 1;
        [fm removeItemAtPath:marker error:nil];
    }
    NSString *text = [NSString stringWithContentsOfFile:requirementPath encoding:NSUTF8StringEncoding error:nil];
    SecRequirementRef requirement = NULL;
    if (!text || SecRequirementCreateWithString((__bridge CFStringRef)text, 0, &requirement) != errSecSuccess) return 1;
    int server = socket(AF_UNIX, SOCK_STREAM, 0);
    struct sockaddr_un address = {0}; address.sun_family = AF_UNIX;
    strlcpy(address.sun_path, socketPath, sizeof(address.sun_path)); unlink(socketPath);
    if (server < 0 || bind(server, (struct sockaddr *)&address, sizeof(address)) != 0
        || chmod(socketPath, 0666) != 0 || listen(server, 8) != 0) return 1;
    int route = socket(AF_ROUTE, SOCK_RAW, 0);
    BOOL owned = NO, requested = NO; double expires = 0; uid_t owner = 0;
    while (!stopping) { @autoreleasepool {
        struct pollfd fds[2] = {{server, POLLIN, 0}, {route, POLLIN, 0}};
        poll(fds, route >= 0 ? 2 : 1, 500);
        if (route >= 0 && (fds[1].revents & POLLIN)) { char buffer[65536]; recv(route, buffer, sizeof(buffer), MSG_DONTWAIT); }
        int client = -1; uid_t uid = 0; BOOL accepted = NO; char command = 's';
        if (fds[0].revents & POLLIN) {
            client = accept(server, NULL, NULL);
            if (client >= 0) {
                struct timeval timeout = {1, 0}; setsockopt(client, SOL_SOCKET, SO_RCVTIMEO, &timeout, sizeof(timeout));
                setsockopt(client, SOL_SOCKET, SO_SNDTIMEO, &timeout, sizeof(timeout));
                accepted = authorized(client, requirement, &uid);
                if (accepted && recv(client, &command, 1, 0) == 1 && (command == '1' || command == '0')) {
                    requested = command == '1'; expires = now() + 12; owner = uid;
                }
            }
        }
        uid_t console = 0; CFStringRef name = SCDynamicStoreCopyConsoleUser(NULL, &console, NULL); if (name) CFRelease(name);
        BOOL suppress = requested && now() < expires && console == owner && owner != 0;
        int error = 0; BOOL up = NO;
        if (suppress) {
            if (!owned) {
                // Persist recovery intent before changing flags, including a daemon crash in between.
                if (!writeRoot([@"restore\n" dataUsingEncoding:NSUTF8StringEncoding], marker, 0600)) error = EIO;
                else owned = YES;
            }
            if (!error) error = setInterface(control, NO, &up);
        } else if (owned) {
            error = setInterface(control, YES, &up);
            if (!error) { owned = NO; [fm removeItemAtPath:marker error:nil]; }
        } else {
            struct ifreq request = {0}; strlcpy(request.ifr_name, "awdl0", sizeof(request.ifr_name));
            if (ioctl(control, SIOCGIFFLAGS, &request) < 0) error = errno; else up = (request.ifr_flags & IFF_UP) != 0;
        }
        if (client >= 0) {
            if (accepted) {
                NSDictionary *status = @{@"version": @1, @"suppressed": @(suppress && !error && !up),
                                         @"interfaceUp": @(up), @"error": error ? @(strerror(error)) : @""};
                NSData *data = [NSJSONSerialization dataWithJSONObject:status options:0 error:nil];
                send(client, data.bytes, data.length, 0);
            }
            close(client);
        }
    }}
    if (owned && setInterface(control, YES, NULL) == 0) [fm removeItemAtPath:marker error:nil];
    unlink(socketPath); close(server); close(control); if (route >= 0) close(route); CFRelease(requirement);
    return 0;
}}
