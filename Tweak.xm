// SwiftNetworkExt — 王者荣耀 12.1.10103 (iOS, non-jailbreak / rootless)
// 只读 ESP 叠层 + 定位/WiFi 伪装 + 镜像隐藏（最小可用版）
// 目标：不写游戏内存，只读 ActorLinker / CameraCacheData 做投影画框
//
// 编译：Theos (Makefile)，产物 SwiftNetworkExt.dylib
// 注入：inject_ipa.py 把它塞进 Payload/smoba.app/Frameworks/libSwiftNetworkExt.dylib
//       并在 UnityFramework 的 LC_LOAD_DYLIB 里注册；然后用 Sideloadly/AltStore 自签

#import <Foundation/Foundation.h>
#import <UIKit/UIKit.h>
#import <CoreLocation/CoreLocation.h>
#import <QuartzCore/QuartzCore.h>
#import <SystemConfiguration/CaptiveNetwork.h>
#import <objc/runtime.h>
#import <objc/message.h>
#import <dlfcn.h>
#import <time.h>
#import <mach/mach.h>
#import <pthread.h>
#import <mach-o/dyld.h>
#import "fishhook.h"

// ---------- 可调参数 ----------
static BOOL  kEspEnabled   = YES;
static BOOL  kFakeLoc      = NO;      // 需要改定位时改 YES
static BOOL  kFakeWifi     = NO;      // 需要改 WiFi 时改 YES
static double kFakeLat     = 31.2325; // 上海 腾讯视频好时光 示例
static double kFakeLng     = 121.4820;
static NSString *kFakeSSID  = @"KFC FREE WIFI";
static NSString *kFakeBSSID = @"74:ea:c8:10:86:40";

static const char *kSelfDylibName = "SwiftNetworkExt"; // 在 dyld 列表里隐藏的名字片段

// ---------- 偏移（offsets_12.1.10103_汇总.json） ----------
enum {
    kCamCache_forward = 0x08, kCamCache_position = 0x14,
    kCamCache_fov = 0x20, kCamCache_near = 0x24, kCamCache_far = 0x28,
    kCamSys_cache = 0x58,

    kActor_ValueComponent = 0x3b8, kActor_MeshActorID = 0x498,
    kActor_ObjID = 0x4ac, kActor_position = 0x4c4,
    kActor_monsterCamp = 0x504, kActor_logicVisible = 0x505,

    kVal_actorHp = 0x38, kVal_actorHpTotal = 0x3c
};

// ---------- 隐藏自己的镜像 ----------
static uint32_t (*orig_image_count)(void) = NULL;
static const char *(*orig_image_name)(uint32_t) = NULL;

static uint32_t my_image_count(void) {
    uint32_t n = orig_image_count ? orig_image_count() : 0;
    return n > 1 ? n - 1 : n;
}
static const char *my_image_name(uint32_t idx) {
    if (!orig_image_name) return NULL;
    uint32_t n = orig_image_count ? orig_image_count() : 0;
    uint32_t cnt = 0;
    for (uint32_t k = 0; k < n; k++) {
        const char *nm = orig_image_name(k);
        if (nm && strstr(nm, kSelfDylibName)) continue;
        if (cnt == idx) return nm;
        cnt++;
    }
    return NULL;
}

static void __attribute__((unused)) installStealth(void) {
    struct rebinding b[2] = {
        {"_dyld_image_count", (void *)my_image_count, (void **)&orig_image_count},
        {"_dyld_get_image_name", (void *)my_image_name, (void **)&orig_image_name},
    };
    rebind_symbols(b, 2);
}

// ---------- 定位 / WiFi 伪装 ----------
typedef CLLocationCoordinate2D (*coordIMP)(id, SEL);
static coordIMP orig_coordinate = NULL;
static CLLocationCoordinate2D hook_coordinate(id self_, SEL _cmd) {
    if (kFakeLoc) {
        CLLocationCoordinate2D c;
        c.latitude = kFakeLat;
        c.longitude = kFakeLng;
        return c;
    }
    return orig_coordinate ? orig_coordinate(self_, _cmd) : CLLocationCoordinate2DMake(0, 0);
}

static void installLocationHooks(void) {
    Class loc = objc_getClass("CLLocation");
    if (!loc) return;
    Method cm = class_getInstanceMethod(loc, sel_registerName("coordinate"));
    if (cm) orig_coordinate = (coordIMP)method_setImplementation(cm, (IMP)hook_coordinate);
    Method m = class_getInstanceMethod(loc, sel_registerName("isSimulatedBySoftware"));
    if (m) method_setImplementation(m, imp_implementationWithBlock(^BOOL(id _self) { return NO; }));
    m = class_getInstanceMethod(loc, sel_registerName("isProducedByAccessory"));
    if (m) method_setImplementation(m, imp_implementationWithBlock(^BOOL(id _self) { return NO; }));
}

static void installWifiHooks(void) {
    // NEHotspotNetwork.SSID / .BSSID (iOS 14+)
    Class ne = objc_getClass("NEHotspotNetwork");
    if (ne) {
        Method m = class_getInstanceMethod(ne, sel_registerName("SSID"));
        if (m) method_setImplementation(m, imp_implementationWithBlock(^NSString *(id _self) { return kFakeWifi ? kFakeSSID : (NSString *)nil; }));
        m = class_getInstanceMethod(ne, sel_registerName("BSSID"));
        if (m) method_setImplementation(m, imp_implementationWithBlock(^NSString *(id _self) { return kFakeWifi ? kFakeBSSID : (NSString *)nil; }));
    }
}

// ---------- il2cpp ----------
typedef void *(*fn_domain_get)(void);
typedef void **(*fn_domain_get_assemblies)(void *, size_t *);
typedef void *(*fn_assembly_get_image)(void *);
typedef uint32_t (*fn_image_get_class_count)(void *);
typedef void *(*fn_image_get_class)(void *, uint32_t);
typedef const char *(*fn_class_get_name)(void *);
typedef const char *(*fn_class_get_namespace)(void *);
typedef void *(*fn_class_get_parent)(void *);

static fn_domain_get p_domain_get = NULL;
static fn_domain_get_assemblies p_domain_get_assemblies = NULL;
static fn_assembly_get_image p_assembly_get_image = NULL;
static fn_image_get_class_count p_image_get_class_count = NULL;
static fn_image_get_class p_image_get_class = NULL;
static fn_class_get_name p_class_get_name = NULL;
static fn_class_get_namespace p_class_get_namespace = NULL;
static fn_class_get_parent p_class_get_parent = NULL;

static void *kCamSystemKlass = NULL;
static void *kCamCacheKlass = NULL;
static void *kActorKlass = NULL;

static void loadIl2cpp(void) {
    p_domain_get = (fn_domain_get)dlsym(RTLD_DEFAULT, "il2cpp_domain_get");
    p_domain_get_assemblies = (fn_domain_get_assemblies)dlsym(RTLD_DEFAULT, "il2cpp_domain_get_assemblies");
    p_assembly_get_image = (fn_assembly_get_image)dlsym(RTLD_DEFAULT, "il2cpp_assembly_get_image");
    p_image_get_class_count = (fn_image_get_class_count)dlsym(RTLD_DEFAULT, "il2cpp_image_get_class_count");
    p_image_get_class = (fn_image_get_class)dlsym(RTLD_DEFAULT, "il2cpp_image_get_class");
    p_class_get_name = (fn_class_get_name)dlsym(RTLD_DEFAULT, "il2cpp_class_get_name");
    p_class_get_namespace = (fn_class_get_namespace)dlsym(RTLD_DEFAULT, "il2cpp_class_get_namespace");
    p_class_get_parent = (fn_class_get_parent)dlsym(RTLD_DEFAULT, "il2cpp_class_get_parent");
    NSLog(@"[SNE] il2cpp domain=%p image_get_class=%p", p_domain_get, p_image_get_class);
}

static void *kCamKlassList[32];
static int kCamKlassCount = 0;

static BOOL classIsA(void *cls, void *base) {
    void *p = cls; int guard = 0;
    while (p && guard++ < 64) {
        if (p == base) return YES;
        p = p_class_get_parent ? p_class_get_parent(p) : NULL;
    }
    return NO;
}
static void addCamKlass(void *cls) {
    for (int i = 0; i < kCamKlassCount; i++) if (kCamKlassList[i] == cls) return;
    if (kCamKlassCount < 32) kCamKlassList[kCamKlassCount++] = cls;
}

static void findKlasses(void) {
    if (!p_domain_get || !p_image_get_class) return;
    size_t n = 0;
    void **asms = p_domain_get_assemblies(p_domain_get(), &n);
    for (size_t i = 0; i < n; i++) {
        if (!asms || !asms[i]) continue;
        void *img = p_assembly_get_image(asms[i]);
        if (!img) continue;
        uint32_t cnt = p_image_get_class_count(img);
        for (uint32_t j = 0; j < cnt; j++) {
            void *cls = p_image_get_class(img, j);
            if (!cls) continue;
            const char *nm = p_class_get_name(cls);
            if (!nm) continue;
            if (!strcmp(nm, "CameraSystem")) kCamSystemKlass = cls;
            else if (!strcmp(nm, "CameraCacheData")) kCamCacheKlass = cls;
            else if (!strcmp(nm, "ActorLinker")) kActorKlass = cls;
        }
    }
    kCamKlassCount = 0;
    if (kCamSystemKlass) addCamKlass(kCamSystemKlass);
    if (kCamSystemKlass && p_class_get_parent) {
        for (size_t i = 0; i < n; i++) {
            if (!asms || !asms[i]) continue;
            void *img = p_assembly_get_image(asms[i]);
            if (!img) continue;
            uint32_t cnt = p_image_get_class_count(img);
            for (uint32_t j = 0; j < cnt; j++) {
                void *cls = p_image_get_class(img, j);
                if (cls && classIsA(cls, kCamSystemKlass)) addCamKlass(cls);
            }
        }
    }
    NSLog(@"[SNE] klass camSys=%p camCache=%p actor=%p camSubs=%d", kCamSystemKlass, kCamCacheKlass, kActorKlass, kCamKlassCount);
}

// ---------- 内存扫描（只读，安全读：读失败返回 0） ----------
#ifdef __cplusplus
extern "C" {
#endif
extern kern_return_t mach_vm_read_overwrite(vm_map_t target_task, uint64_t address, uint64_t size,
                                            uint64_t data, uint64_t *outsize);
#ifdef __cplusplus
}
#endif

static inline BOOL safe_read(uintptr_t addr, void *out, size_t n) {
    if (addr < 0x10000ULL) return NO;
    uint64_t got = 0;
    kern_return_t kr = mach_vm_read_overwrite(mach_task_self(), (uint64_t)addr, (uint64_t)n, (uint64_t)out, &got);
    return (kr == KERN_SUCCESS && got == (uint64_t)n) ? YES : NO;
}
static inline float rf(uintptr_t p, int off) { float v = 0; if (safe_read(p + off, &v, 4)) return v; return 0; }
static inline int32_t ri(uintptr_t p, int off) { int32_t v = 0; if (safe_read(p + off, &v, 4)) return v; return 0; }
static inline uint8_t ru8(uintptr_t p, int off) { uint8_t v = 0; if (safe_read(p + off, &v, 1)) return v; return 0; }
static inline uintptr_t rp(uintptr_t p, int off) { uintptr_t v = 0; if (safe_read(p + off, &v, 8)) return v; return 0; }

static BOOL __attribute__((unused)) plausibleCamCache(uintptr_t p) {
    if (!p || (p & 7) || p < 0x100000000ULL) return NO;
    float fx = rf(p, kCamCache_forward), fy = rf(p, kCamCache_forward + 4), fz = rf(p, kCamCache_forward + 8);
    float len = sqrtf(fx * fx + fy * fy + fz * fz);
    float px = rf(p, kCamCache_position), py = rf(p, kCamCache_position + 4), pz = rf(p, kCamCache_position + 8);
    float fov = rf(p, kCamCache_fov), near = rf(p, kCamCache_near), far = rf(p, kCamCache_far);
    if (!(len > 0.5f && len < 1.5f)) return NO;
    if (!(fabsf(px) < 5000 && fabsf(py) < 5000 && fabsf(pz) < 5000)) return NO;
    if (!((fov > 5 && fov < 179) || (fov > 0.05f && fov < 3.14f))) return NO;
    if (!(near > 0.001f && near < 50)) return NO;
    if (!(far > 10 && far < 50000)) return NO;
    return YES;
}

static BOOL plausibleActor(uintptr_t p) {
    if (!p || (p & 7) || p < 0x100000000ULL) return NO;
    float x = rf(p, kActor_position), y = rf(p, kActor_position + 4), z = rf(p, kActor_position + 8);
    if (!(fabsf(x) < 500 && fabsf(y) < 500 && fabsf(z) < 500)) return NO;
    int32_t oid = ri(p, kActor_ObjID);
    if (!(oid > 0 && oid < 100000000)) return NO;
    uint8_t vis = ru8(p, kActor_logicVisible);
    if (vis > 1) return NO;
    int32_t camp = ri(p, kActor_monsterCamp);
    if (camp < -10 || camp > 100) return NO;
    return YES;
}

typedef void (^RegionBlock)(uintptr_t base, size_t size);

// 公共 SDK 的 mach_vm.h 是 #error，这里手动声明 libsystem 里的实现
#ifdef __cplusplus
extern "C" {
#endif
extern kern_return_t mach_vm_region_recurse(vm_map_t target_task, uint64_t *address, uint64_t *size,
                                            natural_t *nesting_depth, vm_region_recurse_info_t info,
                                            mach_msg_type_number_t *infoCnt);
#ifdef __cplusplus
}
#endif

static void forEachRegion(RegionBlock block) {
    uint64_t addr = 0x100000000ULL;
    for (;;) {
        uint64_t size = 0;
        natural_t depth = 0;
        vm_region_submap_info_data_64_t info;
        mach_msg_type_number_t count = VM_REGION_SUBMAP_INFO_COUNT_64;
        kern_return_t kr = mach_vm_region_recurse(mach_task_self(), &addr, &size, &depth,
                                                  (vm_region_recurse_info_t)&info, &count);
        if (kr != KERN_SUCCESS) break;
        if ((info.protection & (VM_PROT_READ | VM_PROT_WRITE)) == (VM_PROT_READ | VM_PROT_WRITE)
            && size >= 0x1000 && size <= (128ULL << 20)) {
            block((uintptr_t)addr, (size_t)size);
        }
        addr += size;
        if (addr > 0x800000000000ULL) break;
    }
}

static void scanKlassInstances(void *klass, int maxHits, void (^onHit)(uintptr_t)) {
    if (!klass) return;
    uintptr_t k = (uintptr_t)klass;
    __block int hits = 0;
    forEachRegion(^(uintptr_t base, size_t size) {
        if (hits >= maxHits) return;
        uintptr_t p = (base + 7) & ~(uintptr_t)7;
        uintptr_t end = base + size;
        for (; p + 8 <= end && hits < maxHits; p += 8) {
            if (*(volatile uintptr_t *)p == k) {
                onHit(p);
                hits++;
            }
        }
    });
}

// ---------- 采集状态 ----------
#define MAX_ACTORS 512
typedef struct {
    uintptr_t ptr;
    float x, y, z;
    float hp, hptotal;
    int32_t objId;
    int32_t camp;
    uint8_t visible;
} ActorSnap;

typedef struct {
    BOOL valid;
    float camx, camy, camz;
    float fwdx, fwdy, fwdz;
    float fov, near, far;
    int actorCount;
    ActorSnap actors[MAX_ACTORS];
} FrameSnap;

static FrameSnap gSnap;
static pthread_mutex_t gLock = PTHREAD_MUTEX_INITIALIZER;
static dispatch_queue_t gScanQueue;
static BOOL gStarted = NO;
static volatile int gDbgScanMs = 0, gDbgActors = 0, gDbgCam = 0;

static uintptr_t gCamInstCache = 0, gCamCacheCache = 0;
static uintptr_t gActorCachePtrs[MAX_ACTORS];
static int gActorCacheN = 0;
static CFAbsoluteTime gLastFullScan = 0;
static volatile int gDbgCamInstances = 0, gDbgCamValid = 0;
static volatile float gDbgFwdLen = 0, gDbgFov = 0, gDbgNear = 0, gDbgFar = 0;
static volatile float gDbgCamX = 0, gDbgCamY = 0, gDbgCamZ = 0;

static void scanFrame(void) {
    CFAbsoluteTime t0 = CFAbsoluteTimeGetCurrent();
    BOOL full = (gLastFullScan == 0) || ((t0 - gLastFullScan) > 8.0) || (gActorCacheN == 0) || (gCamCacheCache == 0);
    if (full) {
        gLastFullScan = t0;
        // ---- 相机实例：CameraSystem 及其子类（必须 +0x58 指向的缓存通过校验）
        __block int camN = 0, camValid = 0;
        __block uintptr_t bestCd = 0, bestInst = 0;
        for (int ki = 0; ki < kCamKlassCount; ki++) {
            scanKlassInstances(kCamKlassList[ki], 512, ^(uintptr_t p) {
                camN++;
                uintptr_t cd = rp(p, kCamSys_cache);
                if (plausibleCamCache(cd)) {
                    camValid++;
                    if (!bestCd) { bestCd = cd; bestInst = p; }
                }
            });
        }
        gDbgCamInstances = camN;
        gDbgCamValid = camValid;
        if (bestCd) { gCamInstCache = bestInst; gCamCacheCache = bestCd; }
        // ---- actor 实例缓存
        gActorCacheN = 0;
        if (kActorKlass) {
            scanKlassInstances(kActorKlass, 4096, ^(uintptr_t p) {
                if (gActorCacheN >= MAX_ACTORS) return;
                if (!plausibleActor(p)) return;
                gActorCachePtrs[gActorCacheN++] = p;
            });
        }
    }

    FrameSnap *snap = (FrameSnap *)calloc(1, sizeof(FrameSnap));
    if (!snap) return;

    // 相机字段（每次刷新都重新读，位置会变）
    if (gCamCacheCache) {
        uintptr_t cd = gCamCacheCache;
        float fx = rf(cd, kCamCache_forward), fy = rf(cd, kCamCache_forward + 4), fz = rf(cd, kCamCache_forward + 8);
        float fov = rf(cd, kCamCache_fov), near = rf(cd, kCamCache_near), far = rf(cd, kCamCache_far);
        float cx = rf(cd, kCamCache_position), cy = rf(cd, kCamCache_position + 4), cz = rf(cd, kCamCache_position + 8);
        gDbgFwdLen = sqrtf(fx * fx + fy * fy + fz * fz);
        gDbgFov = fov; gDbgNear = near; gDbgFar = far;
        gDbgCamX = cx; gDbgCamY = cy; gDbgCamZ = cz;
        if (fov > 0.001f) {
            snap->valid = YES;
            snap->camx = cx; snap->camy = cy; snap->camz = cz;
            snap->fwdx = fx; snap->fwdy = fy; snap->fwdz = fz;
            snap->fov = fov; snap->near = near; snap->far = far;
        }
    }

    // Actor 字段
    int count = 0;
    for (int i = 0; i < gActorCacheN && count < MAX_ACTORS; i++) {
        uintptr_t p = gActorCachePtrs[i];
        if (!p) continue;
        float x = rf(p, kActor_position), y = rf(p, kActor_position + 4), z = rf(p, kActor_position + 8);
        int32_t oid = ri(p, kActor_ObjID);
        if (!(oid > 0 && oid < 100000000)) continue;
        if (!(fabsf(x) < 500 && fabsf(y) < 500 && fabsf(z) < 500)) continue;
        ActorSnap *a = &snap->actors[count];
        a->ptr = p;
        a->x = x; a->y = y; a->z = z;
        a->objId = oid;
        a->camp = ri(p, kActor_monsterCamp);
        a->visible = ru8(p, kActor_logicVisible);
        uintptr_t vc = rp(p, kActor_ValueComponent);
        if (vc && (vc & 7) == 0 && vc > 0x100000000ULL) {
            a->hp = rf(vc, kVal_actorHp);
            a->hptotal = rf(vc, kVal_actorHpTotal);
        }
        count++;
    }
    snap->actorCount = count;

    pthread_mutex_lock(&gLock);
    memcpy(&gSnap, snap, sizeof(FrameSnap));
    pthread_mutex_unlock(&gLock);
    gDbgCam = snap->valid ? 1 : 0;
    gDbgActors = snap->actorCount;
    gDbgScanMs = (int)((CFAbsoluteTimeGetCurrent() - t0) * 1000.0);
    free(snap);
}

// ---------- 投影 ----------
static void project(double wx, double wy, double wz, const FrameSnap *s,
                    double sw, double sh, double *ox, double *oy, double *oz) {
    double fovRad = (s->fov > 10.0) ? (s->fov * M_PI / 180.0) : s->fov;
    double fx = s->fwdx, fy = s->fwdy, fz = s->fwdz;
    double fl = sqrt(fx * fx + fy * fy + fz * fz);
    if (fl < 1e-6) { *oz = -1; return; }
    fx /= fl; fy /= fl; fz /= fl;
    // right = f x up
    double rx = -fz, ry = 0, rz = fx;   // cross(f,(0,1,0))
    double rl = sqrt(rx * rx + rz * rz);
    if (rl < 1e-6) { *oz = -1; return; }
    rx /= rl; rz /= rl;
    // up = right x f
    double ux = ry * fz - rz * fy;
    double uy = rz * fx - rx * fz;
    double uz = rx * fy - ry * fx;
    double dx = wx - s->camx, dy = wy - s->camy, dz = wz - s->camz;
    double z = dx * fx + dy * fy + dz * fz;
    *oz = z;
    if (z <= s->near) return;
    double x = dx * rx + dy * ry + dz * rz;
    double y = dx * ux + dy * uy + dz * uz;
    double t = tan(fovRad * 0.5);
    double asp = sw / sh;
    double ndcX = x / (z * t * asp);
    double ndcY = y / (z * t);
    *ox = (ndcX * 0.5 + 0.5) * sw;
    *oy = (0.5 - ndcY * 0.5) * sh;
}

// ---------- 叠层 ----------
static UIWindow *gWin = nil;
static CAShapeLayer *gBoxLayer = nil;
static CAShapeLayer *gHpLayer = nil;
static CAShapeLayer *gHpBgLayer = nil;
static UILabel *gDbgLabel = nil;

static void buildOverlay(void) {
    dispatch_async(dispatch_get_main_queue(), ^{
        CGRect b = [UIScreen mainScreen].bounds;
        gWin = [[UIWindow alloc] initWithFrame:b];
        gWin.windowLevel = UIWindowLevelAlert + 1;
        gWin.userInteractionEnabled = NO;
        gWin.backgroundColor = [UIColor clearColor];
        gWin.rootViewController = [[UIViewController alloc] init];
        gWin.rootViewController.view.backgroundColor = [UIColor clearColor];
        gWin.hidden = NO;

        gBoxLayer = [CAShapeLayer layer];
        gBoxLayer.frame = b;
        gBoxLayer.fillColor = [UIColor clearColor].CGColor;
        gBoxLayer.strokeColor = [UIColor colorWithRed:1 green:0.15 blue:0.15 alpha:0.95].CGColor;
        gBoxLayer.lineWidth = 1.5;

        gHpBgLayer = [CAShapeLayer layer];
        gHpBgLayer.frame = b;
        gHpBgLayer.fillColor = [UIColor colorWithWhite:0 alpha:0.55].CGColor;

        gHpLayer = [CAShapeLayer layer];
        gHpLayer.frame = b;
        gHpLayer.fillColor = [UIColor colorWithRed:0.2 green:0.95 blue:0.3 alpha:0.95].CGColor;

        [gWin.layer addSublayer:gHpBgLayer];
        [gWin.layer addSublayer:gHpLayer];
        [gWin.layer addSublayer:gBoxLayer];

        gDbgLabel = [[UILabel alloc] initWithFrame:CGRectMake(6, 70, 400, 90)];
        gDbgLabel.backgroundColor = [UIColor colorWithWhite:0 alpha:0.35];
        gDbgLabel.textColor = [UIColor colorWithRed:1 green:0.9 blue:0.2 alpha:1];
        gDbgLabel.font = [UIFont monospacedSystemFontOfSize:11 weight:UIFontWeightMedium];
        gDbgLabel.numberOfLines = 0;
        gDbgLabel.text = @"SNE loading";
        [gWin addSubview:gDbgLabel];
    });
}

static void renderOverlay(void) {
    if (!gWin || !gBoxLayer) return;
    FrameSnap s;
    pthread_mutex_lock(&gLock);
    s = gSnap;
    pthread_mutex_unlock(&gLock);

    NSString *dbg = [NSString stringWithFormat:@"SNE cam=%d act=%d scan=%dms cls=%d/%d/%d sub=%d ci=%d cv=%d\nf=%.2f fov=%.1f n=%.2f far=%.0f\npos=%.0f,%.0f,%.0f",
        gDbgCam, gDbgActors, gDbgScanMs,
        kCamSystemKlass ? 1 : 0, kCamCacheKlass ? 1 : 0, kActorKlass ? 1 : 0,
        kCamKlassCount, gDbgCamInstances, gDbgCamValid,
        gDbgFwdLen, gDbgFov, gDbgNear, gDbgFar,
        gDbgCamX, gDbgCamY, gDbgCamZ];
    dispatch_async(dispatch_get_main_queue(), ^{
        if (gDbgLabel) gDbgLabel.text = dbg;
    });

    if (!s.valid || !kEspEnabled) {
        gBoxLayer.path = nil; gHpLayer.path = nil; gHpBgLayer.path = nil;
        return;
    }
    CGRect b = [UIScreen mainScreen].bounds;
    double sw = b.size.width, sh = b.size.height;

    UIBezierPath *boxes = [UIBezierPath bezierPath];
    UIBezierPath *hp = [UIBezierPath bezierPath];
    UIBezierPath *hpbg = [UIBezierPath bezierPath];

    for (int i = 0; i < s.actorCount; i++) {
        ActorSnap *a = &s.actors[i];
        if (!a->visible) continue;
        if (a->hptotal <= 0.0f || a->hp <= 0.0f) continue;
        double x0, y0, z0;
        project(a->x, a->y, a->z, &s, sw, sh, &x0, &y0, &z0);
        double x1, y1, z1;
        project(a->x, a->y + 1.8, a->z, &s, sw, sh, &x1, &y1, &z1);
        if (z0 <= s.near) continue;
        if (x0 < -200 || x0 > sw + 200 || y0 < -200 || y0 > sh + 200) continue;

        double topY = y1, botY = y0;
        if (topY > botY) { double t = topY; topY = botY; botY = t; }
        double h = botY - topY;
        if (h < 4 || h > sh * 0.9) continue;
        double w = h * 0.42;
        double lx = x0 - w / 2, rx = x0 + w / 2;

        [boxes moveToPoint:CGPointMake(lx, topY)];
        [boxes addLineToPoint:CGPointMake(rx, topY)];
        [boxes addLineToPoint:CGPointMake(rx, botY)];
        [boxes addLineToPoint:CGPointMake(lx, botY)];
        [boxes closePath];

        double barH = fmax(3.0, h * 0.045);
        double barY = topY - barH - 3.0;
        double ratio = a->hp / a->hptotal;
        if (ratio < 0) ratio = 0;
        if (ratio > 1) ratio = 1;

        [hpbg appendPath:[UIBezierPath bezierPathWithRect:CGRectMake(lx, barY, w, barH)]];
        [hp appendPath:[UIBezierPath bezierPathWithRect:CGRectMake(lx, barY, w * ratio, barH)]];
    }

    dispatch_async(dispatch_get_main_queue(), ^{
        gBoxLayer.path = boxes.CGPath;
        gHpLayer.path = hp.CGPath;
        gHpBgLayer.path = hpbg.CGPath;
    });
}

// ---------- 启动 ----------
static void startESP(void) {
    if (gStarted) return;
    gStarted = YES;
    gScanQueue = dispatch_queue_create("com.apple.network.ext", DISPATCH_QUEUE_SERIAL);
    buildOverlay();
    dispatch_source_t scanTimer = dispatch_source_create(DISPATCH_SOURCE_TYPE_TIMER, 0, 0, gScanQueue);
    dispatch_source_set_timer(scanTimer, dispatch_time(DISPATCH_TIME_NOW, 2 * NSEC_PER_SEC), 2 * NSEC_PER_SEC, 100 * NSEC_PER_MSEC);
    dispatch_source_set_event_handler(scanTimer, ^{
        if (!kCamSystemKlass && !kCamCacheKlass && !kActorKlass) {
            loadIl2cpp();
            findKlasses();
        }
        if (kCamSystemKlass || kCamCacheKlass || kActorKlass) scanFrame();
    });
    dispatch_resume(scanTimer);

    dispatch_source_t uiTimer = dispatch_source_create(DISPATCH_SOURCE_TYPE_TIMER, 0, 0, dispatch_get_main_queue());
    dispatch_source_set_timer(uiTimer, dispatch_time(DISPATCH_TIME_NOW, 100 * NSEC_PER_MSEC), 100 * NSEC_PER_MSEC, 20 * NSEC_PER_MSEC);
    dispatch_source_set_event_handler(uiTimer, ^{ renderOverlay(); });
    dispatch_resume(uiTimer);
}

__attribute__((constructor)) static void tweak_init(void) {
    @autoreleasepool {
        // 1) 尽早隐藏镜像（先关：排查 tersafe 崩溃）
        // installStealth();
        // 2) 定位/WiFi
        installLocationHooks();
        installWifiHooks();
        // 3) ESP（延迟 3 秒等 Unity / il2cpp 初始化）
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 3 * NSEC_PER_SEC), dispatch_get_main_queue(), ^{
            startESP();
        });
        NSLog(@"[SNE] loaded");
    }
}