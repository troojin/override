#import <Foundation/Foundation.h>
#import <mach-o/dyld.h>
#import <os/lock.h>
#import <stdint.h>
#import <stdlib.h>
#import <string.h>
#include <string>
#include "Luau/Allocator.h"
#include "Luau/Ast.h"
#include "Luau/BytecodeBuilder.h"
#include "Luau/Compiler.h"
#include "Luau/Parser.h"
#import "config/Offsets.h"
#import "runtime/env/OverrideEnvAPI.h"
#import "runtime/bridge/OverrideLuaAPI.h"
#import "runtime/bridge/ScriptBridge.h"
#import "ui/ModMenuView.h"

namespace {

using OverrideOffsets::VersionOffsets;

static constexpr size_t kWHSJStepSlot      = 9;
static constexpr size_t kVtablePrefixSlots = 2;
static constexpr size_t kVtableCopySlots   = 16;

struct MutexGuardLayout {
    void *mutexPtr;
    uint8_t locked;
    uint8_t pad[7];
};

using FnMutexLock             = void (*)(MutexGuardLayout *guard, void *mtx, int tryFlag);
using FnMutexUnlock           = void (*)(MutexGuardLayout *guard);
using FnWHSJStep              = uint64_t (*)(void *job, const void *stats);
using FnLuaNewThread          = lua_State *(*)(lua_State *L);
using FnLuaGetTop             = int (*)(lua_State *L);
using FnLuaSetTop             = void (*)(lua_State *L, int idx);
using FnLuaReplace            = void (*)(lua_State *L, int idx);
using FnLuaToLString          = const char *(*)(lua_State *L, int idx, size_t *len);
using FnLuaGetThreadData      = void *(*)(lua_State *L);
using FnLuauLoad              = int (*)(lua_State *L, const char *chunkname, const char *data, size_t size, int env);
using FnSetProtoCaps          = void (*)(lua_State *L, int idx, const uint64_t *capsPtr);
using FnSpawnCFunction        = int (*)(lua_State *L);
using FnSandboxThread         = void (*)(lua_State *L);
using FnTaskSpawn             = int (*)(lua_State *L);
using FnGetSingleSurfaceApp   = void *(*)(void);
using FnSingleSurfaceIsInGame = bool (*)(void *app);

static const uint64_t kFullCapabilities = 0xFFFFFFFFFFFFFFFFULL;

struct ResolvedAPI {
    intptr_t slide = 0;
    const VersionOffsets *off = nullptr;
    FnMutexLock mutexLock = nullptr;
    FnMutexUnlock mutexUnlock = nullptr;
    FnLuaNewThread luaNewThread = nullptr;
    FnLuaGetTop luaGetTop = nullptr;
    FnLuaSetTop luaSetTop = nullptr;
    FnLuaReplace luaReplace = nullptr;
    FnLuaToLString luaToLString = nullptr;
    FnLuaGetThreadData luaGetThreadData = nullptr;
    FnLuauLoad luauLoad = nullptr;
    const uint8_t *opcodeTable = nullptr;
    FnSetProtoCaps setProtoCaps = nullptr;
    FnSpawnCFunction spawnCFunction = nullptr;
    FnSandboxThread sandboxThread = nullptr;
    FnTaskSpawn taskSpawn = nullptr;
    FnGetSingleSurfaceApp getSingleSurfaceApp = nullptr;
    FnSingleSurfaceIsInGame singleSurfaceIsInGame = nullptr;

    bool valid() const {
        return slide != 0 && off != nullptr && luaNewThread && luaGetTop && luaSetTop &&
               luaToLString && luaGetThreadData && luauLoad && opcodeTable &&
               setProtoCaps && spawnCFunction;
    }
};

struct ScopedUnfairLock {
    os_unfair_lock *lk;
    explicit ScopedUnfairLock(os_unfair_lock *l) : lk(l) { os_unfair_lock_lock(lk); }
    ~ScopedUnfairLock() { os_unfair_lock_unlock(lk); }
};

static ResolvedAPI gAPI;
static OverrideLuaAPI gEnvAPI;
static lua_State *gRegisteredEnvState = nullptr;
static NSString *gLastAttachDiag = nil;
static os_unfair_lock gBridgeLock = OS_UNFAIR_LOCK_INIT;
static NSMutableArray<NSString *> *gExecQueue = nil;

static void *gHookedJob = nullptr;
static void **gOrigVtable = nullptr;
static void *gCloneVtableStorage[kVtablePrefixSlots + kVtableCopySlots] = {};
static FnWHSJStep gOrigStep = nullptr;
static void *gScriptContext = nullptr;
static lua_State *gGlobalState = nullptr;
static bool gAttached = false;
static bool gPendingRetryScheduled = false;
static __thread bool gInExec = false;

static NSMutableArray<NSString *> *queueLocked() {
    if (!gExecQueue) {
        gExecQueue = [NSMutableArray array];
    }
    return gExecQueue;
}

static bool isPlausiblePtr(uintptr_t p) {
    uintptr_t stripped = p & 0x00FFFFFFFFFFFFFFULL;
    return stripped >= 0x100000000ULL && stripped < 0x0000800000000000ULL && (stripped & 0x7ULL) == 0;
}

static bool isPlausibleAnyAlignPtr(uintptr_t p) {
    uintptr_t stripped = p & 0x00FFFFFFFFFFFFFFULL;
    return stripped >= 0x100000000ULL && stripped < 0x0000800000000000ULL;
}

static std::string readJobName(uintptr_t jobAddr) {
    if (!isPlausiblePtr(jobAddr)) {
        return {};
    }
    const uint8_t *s = reinterpret_cast<const uint8_t *>(jobAddr + 0x18);
    int8_t tag = static_cast<int8_t>(s[23]);
    if (tag < 0) {
        uintptr_t ptr = *reinterpret_cast<const uintptr_t *>(s);
        size_t len = *reinterpret_cast<const size_t *>(s + 8);
        if (!isPlausibleAnyAlignPtr(ptr) || len == 0 || len > 64) {
            return {};
        }
        return std::string(reinterpret_cast<const char *>(ptr), len);
    }
    uint8_t len = static_cast<uint8_t>(tag);
    if (len == 0 || len > 22) {
        return {};
    }
    return std::string(reinterpret_cast<const char *>(s), len);
}

static const VersionOffsets *selectVersionOffsets() {
    NSString *ver = [[NSBundle mainBundle] objectForInfoDictionaryKey:@"CFBundleShortVersionString"];
    return OverrideOffsets::findOffsetsForVersion([ver isKindOfClass:[NSString class]] ? ver.UTF8String : nullptr);
}

static bool compileForRoblox(const char *src, size_t len, std::string &outBytecode, std::string &outError);

static int bridgeCompileAndLoad(lua_State *L, const char *source, size_t len, const char *chunkname) {
    if (!L || !source || !gAPI.luauLoad || !gEnvAPI.pushlstring || !gAPI.setProtoCaps) {
        return 1;
    }
    std::string bytecode;
    std::string compileErr;
    if (!compileForRoblox(source, len, bytecode, compileErr)) {
        if (compileErr.empty()) {
            compileErr = "compile error";
        }
        gEnvAPI.pushlstring(L, compileErr.data(), compileErr.size());
        return 1;
    }
    const char *cname = (chunkname && chunkname[0]) ? chunkname : "=Override";
    int st = gAPI.luauLoad(L, cname, bytecode.data(), bytecode.size(), 0);
    if (st == 0) {
        gAPI.setProtoCaps(L, -1, &kFullCapabilities);
    }
    return st;
}

static uint32_t bridgeGetIdentity(lua_State *L) {
    if (!L || !gAPI.luaGetThreadData || !gAPI.off) {
        return 0;
    }
    uint8_t *extra = reinterpret_cast<uint8_t *>(gAPI.luaGetThreadData(L));
    if (!isPlausiblePtr(reinterpret_cast<uintptr_t>(extra))) {
        return 0;
    }
    return *reinterpret_cast<uint32_t *>(extra + gAPI.off->extraIdentity);
}

static void bridgeSetIdentity(lua_State *L, uint32_t identity) {
    if (!L || !gAPI.luaGetThreadData || !gAPI.off) {
        return;
    }
    uint8_t *extra = reinterpret_cast<uint8_t *>(gAPI.luaGetThreadData(L));
    if (!isPlausiblePtr(reinterpret_cast<uintptr_t>(extra))) {
        return;
    }
    *reinterpret_cast<uint32_t *>(extra + gAPI.off->extraIdentity) = identity;
}

static uint64_t bridgeGetCapabilities(lua_State *L) {
    if (!L || !gAPI.luaGetThreadData || !gAPI.off) {
        return 0;
    }
    uint8_t *extra = reinterpret_cast<uint8_t *>(gAPI.luaGetThreadData(L));
    if (!isPlausiblePtr(reinterpret_cast<uintptr_t>(extra))) {
        return 0;
    }
    return *reinterpret_cast<uint64_t *>(extra + gAPI.off->extraCapabilities);
}

static void bridgeSetCapabilities(lua_State *L, uint64_t caps) {
    if (!L || !gAPI.luaGetThreadData || !gAPI.off) {
        return;
    }
    uint8_t *extra = reinterpret_cast<uint8_t *>(gAPI.luaGetThreadData(L));
    if (!isPlausiblePtr(reinterpret_cast<uintptr_t>(extra))) {
        return;
    }
    *reinterpret_cast<uint64_t *>(extra + 0x38) = caps;
    *reinterpret_cast<uint64_t *>(extra + gAPI.off->extraCapabilities) = caps;
}

static void bridgeLogMessage(const char *msg) {
    if (!msg) {
        return;
    }
    NSString *ns = [NSString stringWithUTF8String:msg];
    if (ns) {
        [ModMenuManager appendLog:ns];
    }
}

static int bridgeGetRef(lua_State *L, int ref) {
    if (!L || !gEnvAPI.rawgeti || !gEnvAPI.pushnil) {
        return 0;
    }
    if (ref <= 0) {
        gEnvAPI.pushnil(L);
        return 0;
    }
    return gEnvAPI.rawgeti(L, OVERRIDE_LUA_REGISTRYINDEX, ref);
}

static void populateEnvAPI(intptr_t slide, const VersionOffsets *off) {
    auto at = [slide](uintptr_t rva) -> uintptr_t {
        return rva ? (static_cast<uintptr_t>(slide) + rva) : 0;
    };
    memset(&gEnvAPI, 0, sizeof(gEnvAPI));
    gEnvAPI.slide = slide;
    gEnvAPI.offsets = off;
    gEnvAPI.toobject = reinterpret_cast<decltype(gEnvAPI.toobject)>(at(off->luaAToObject));
    gEnvAPI.newthread = reinterpret_cast<decltype(gEnvAPI.newthread)>(at(off->luaNewThread));
    gEnvAPI.xpush = reinterpret_cast<decltype(gEnvAPI.xpush)>(at(off->luaXPush));
    gEnvAPI.xmove = reinterpret_cast<decltype(gEnvAPI.xmove)>(at(off->luaXMove));
    gEnvAPI.getthreaddata = reinterpret_cast<decltype(gEnvAPI.getthreaddata)>(at(off->luaGetThreadData));
    gEnvAPI.setthreaddata = reinterpret_cast<decltype(gEnvAPI.setthreaddata)>(at(off->luaSetThreadData));
    gEnvAPI.gettop = reinterpret_cast<decltype(gEnvAPI.gettop)>(at(off->luaGetTop));
    gEnvAPI.settop = reinterpret_cast<decltype(gEnvAPI.settop)>(at(off->luaSetTop));
    gEnvAPI.pushvalue = reinterpret_cast<decltype(gEnvAPI.pushvalue)>(at(off->luaPushValue));
    gEnvAPI.remove = reinterpret_cast<decltype(gEnvAPI.remove)>(at(off->luaRemove));
    gEnvAPI.insert = reinterpret_cast<decltype(gEnvAPI.insert)>(at(off->luaInsert));
    gEnvAPI.replace = reinterpret_cast<decltype(gEnvAPI.replace)>(at(off->luaReplace));
    gEnvAPI.type = reinterpret_cast<decltype(gEnvAPI.type)>(at(off->luaType));
    gEnvAPI.typename_fn = reinterpret_cast<decltype(gEnvAPI.typename_fn)>(at(off->luaTypename));
    gEnvAPI.iscfunction = reinterpret_cast<decltype(gEnvAPI.iscfunction)>(at(off->luaIsCFunction));
    gEnvAPI.isLfunction = reinterpret_cast<decltype(gEnvAPI.isLfunction)>(at(off->luaIsLFunction));
    gEnvAPI.tolstring = reinterpret_cast<decltype(gEnvAPI.tolstring)>(at(off->luaToLString));
    gEnvAPI.toboolean = reinterpret_cast<decltype(gEnvAPI.toboolean)>(at(off->luaToBoolean));
    gEnvAPI.tonumberx = reinterpret_cast<decltype(gEnvAPI.tonumberx)>(at(off->luaToNumberX));
    gEnvAPI.tointegerx = reinterpret_cast<decltype(gEnvAPI.tointegerx)>(at(off->luaToIntegerX));
    gEnvAPI.objlen = reinterpret_cast<decltype(gEnvAPI.objlen)>(at(off->luaObjLen));
    gEnvAPI.tocfunction = reinterpret_cast<decltype(gEnvAPI.tocfunction)>(at(off->luaToCFunction));
    gEnvAPI.touserdata = reinterpret_cast<decltype(gEnvAPI.touserdata)>(at(off->luaToUserdata));
    gEnvAPI.touserdatatagged = reinterpret_cast<decltype(gEnvAPI.touserdatatagged)>(at(off->luaToUserdataTagged));
    gEnvAPI.getuserdatatag = reinterpret_cast<decltype(gEnvAPI.getuserdatatag)>(at(off->luaGetUserdataTag));
    gEnvAPI.newuserdatataggedwithmetatable = reinterpret_cast<decltype(gEnvAPI.newuserdatataggedwithmetatable)>(at(off->luaNewUserdataTaggedMetatable));
    gEnvAPI.pushnil = reinterpret_cast<decltype(gEnvAPI.pushnil)>(at(off->luaPushNil));
    gEnvAPI.pushnumber = reinterpret_cast<decltype(gEnvAPI.pushnumber)>(at(off->luaPushNumber));
    gEnvAPI.pushinteger = reinterpret_cast<decltype(gEnvAPI.pushinteger)>(at(off->luaPushInteger));
    gEnvAPI.pushlstring = reinterpret_cast<decltype(gEnvAPI.pushlstring)>(at(off->luaPushLString));
    gEnvAPI.pushstring = reinterpret_cast<decltype(gEnvAPI.pushstring)>(at(off->luaPushString));
    gEnvAPI.pushboolean = reinterpret_cast<decltype(gEnvAPI.pushboolean)>(at(off->luaPushBoolean));
    gEnvAPI.pushcclosurek = reinterpret_cast<decltype(gEnvAPI.pushcclosurek)>(at(off->luaPushCClosureK));
    gEnvAPI.pushlightuserdata = reinterpret_cast<decltype(gEnvAPI.pushlightuserdata)>(at(off->luaPushLightUserdata));
    gEnvAPI.pushthread = reinterpret_cast<decltype(gEnvAPI.pushthread)>(at(off->luaPushThread));
    gEnvAPI.createtable = reinterpret_cast<decltype(gEnvAPI.createtable)>(at(off->luaCreateTable));
    gEnvAPI.gettable = reinterpret_cast<decltype(gEnvAPI.gettable)>(at(off->luaGetTable));
    gEnvAPI.getfield = reinterpret_cast<decltype(gEnvAPI.getfield)>(at(off->luaGetField));
    gEnvAPI.rawgetfield = reinterpret_cast<decltype(gEnvAPI.rawgetfield)>(at(off->luaRawGetField));
    gEnvAPI.rawget = reinterpret_cast<decltype(gEnvAPI.rawget)>(at(off->luaRawGet));
    gEnvAPI.rawgeti = reinterpret_cast<decltype(gEnvAPI.rawgeti)>(at(off->luaRawGetI));
    gEnvAPI.settable = reinterpret_cast<decltype(gEnvAPI.settable)>(at(off->luaSetTable));
    gEnvAPI.setfield = reinterpret_cast<decltype(gEnvAPI.setfield)>(at(off->luaSetField));
    gEnvAPI.rawsetfield = reinterpret_cast<decltype(gEnvAPI.rawsetfield)>(at(off->luaRawSetField));
    gEnvAPI.rawset = reinterpret_cast<decltype(gEnvAPI.rawset)>(at(off->luaRawSet));
    gEnvAPI.rawseti = reinterpret_cast<decltype(gEnvAPI.rawseti)>(at(off->luaRawSetI));
    gEnvAPI.getmetatable = reinterpret_cast<decltype(gEnvAPI.getmetatable)>(at(off->luaGetMetatable));
    gEnvAPI.setmetatable = reinterpret_cast<decltype(gEnvAPI.setmetatable)>(at(off->luaSetMetatable));
    gEnvAPI.getreadonly = reinterpret_cast<decltype(gEnvAPI.getreadonly)>(at(off->luaGetReadOnly));
    gEnvAPI.setreadonly = reinterpret_cast<decltype(gEnvAPI.setreadonly)>(at(off->luaSetReadOnly));
    gEnvAPI.setsafeenv = reinterpret_cast<decltype(gEnvAPI.setsafeenv)>(at(off->luaSetSafeEnv));
    gEnvAPI.setfenv = reinterpret_cast<decltype(gEnvAPI.setfenv)>(at(off->luaSetFenv));
    gEnvAPI.getfenv = reinterpret_cast<decltype(gEnvAPI.getfenv)>(at(off->luaGetFenv));
    gEnvAPI.next = reinterpret_cast<decltype(gEnvAPI.next)>(at(off->luaNext));
    gEnvAPI.getupvalue = reinterpret_cast<decltype(gEnvAPI.getupvalue)>(at(off->luaGetUpvalue));
    gEnvAPI.setupvalue = reinterpret_cast<decltype(gEnvAPI.setupvalue)>(at(off->luaSetUpvalue));
    gEnvAPI.ref = reinterpret_cast<decltype(gEnvAPI.ref)>(at(off->luaRef));
    gEnvAPI.unref = reinterpret_cast<decltype(gEnvAPI.unref)>(at(off->luaUnref));
    gEnvAPI.getref = bridgeGetRef;
    gEnvAPI.clonefunction = reinterpret_cast<decltype(gEnvAPI.clonefunction)>(at(off->luaCloneFunction));
    gEnvAPI.namecallatom = reinterpret_cast<decltype(gEnvAPI.namecallatom)>(at(off->luaNamecallAtom));
    gEnvAPI.call = reinterpret_cast<decltype(gEnvAPI.call)>(at(off->luaCall));
    gEnvAPI.pcall = reinterpret_cast<decltype(gEnvAPI.pcall)>(at(off->luaPCall));
    gEnvAPI.luau_load = reinterpret_cast<decltype(gEnvAPI.luau_load)>(at(off->luauLoad));
    gEnvAPI.luaD_call = reinterpret_cast<decltype(gEnvAPI.luaD_call)>(at(off->luaDCallYield));
    gEnvAPI.luaD_pcall = reinterpret_cast<decltype(gEnvAPI.luaD_pcall)>(at(off->luaDPcall));
    gEnvAPI.luaF_call = reinterpret_cast<decltype(gEnvAPI.luaF_call)>(at(off->luaFCall));
    gEnvAPI.visitgco = reinterpret_cast<decltype(gEnvAPI.visitgco)>(at(off->luaMVisitGco));
    gEnvAPI.newLclosure = reinterpret_cast<decltype(gEnvAPI.newLclosure)>(at(off->luaFNewLclosure));
    gEnvAPI.newCclosure = reinterpret_cast<decltype(gEnvAPI.newCclosure)>(at(off->luaFNewCclosure));
    gEnvAPI.copyProto = reinterpret_cast<decltype(gEnvAPI.copyProto)>(at(off->luaFCopyProto));
    gEnvAPI.newLstr = reinterpret_cast<decltype(gEnvAPI.newLstr)>(at(off->luaSNewLstr));
    gEnvAPI.set_proto_caps = reinterpret_cast<decltype(gEnvAPI.set_proto_caps)>(at(off->setProtoCapabilities));
    gEnvAPI.compile_and_load = bridgeCompileAndLoad;
    gEnvAPI.task_spawn = reinterpret_cast<decltype(gEnvAPI.task_spawn)>(at(off->taskSpawn));
    gEnvAPI.sandbox_thread = reinterpret_cast<decltype(gEnvAPI.sandbox_thread)>(at(off->sandboxThread));
    gEnvAPI.get_identity = bridgeGetIdentity;
    gEnvAPI.set_identity = bridgeSetIdentity;
    gEnvAPI.get_capabilities = bridgeGetCapabilities;
    gEnvAPI.set_capabilities = bridgeSetCapabilities;
    gEnvAPI.log_message = bridgeLogMessage;
}

static void ensureEnvRegistered(lua_State *baseState, void *sc) {
    if (!baseState || !gAPI.valid()) {
        return;
    }
    if (gRegisteredEnvState == baseState) {
        return;
    }
    if (gRegisteredEnvState != nullptr) {
        OverrideResetEnvAPI();
    }
    gEnvAPI.base_state = baseState;
    gEnvAPI.script_context = sc;
    OverrideRegisterEnvAPI(baseState, &gEnvAPI);
    gRegisteredEnvState = baseState;
    [ModMenuManager appendLog:[NSString stringWithFormat:@"Env registered on VM L=0x%lx", (unsigned long)baseState]];
}

static bool resolveRobloxLib() {
    if (gAPI.valid()) {
        return true;
    }
    uint32_t count = _dyld_image_count();
    intptr_t slide = 0;
    bool found = false;
    for (uint32_t i = 0; i < count; i++) {
        const char *name = _dyld_get_image_name(i);
        if (!name) {
            continue;
        }
        if (strstr(name, "RobloxLib.framework/RobloxLib") != nullptr) {
            slide = _dyld_get_image_vmaddr_slide(i);
            found = true;
            break;
        }
    }
    if (!found) {
        gLastAttachDiag = @"RobloxLib.framework/RobloxLib not loaded";
        return false;
    }

    const VersionOffsets *off = selectVersionOffsets();
    auto at = [slide](uintptr_t rva) -> uintptr_t {
        return rva ? (static_cast<uintptr_t>(slide) + rva) : 0;
    };

    gAPI.slide                 = slide;
    gAPI.off                   = off;
    gAPI.mutexLock             = reinterpret_cast<FnMutexLock>(at(off->mutexLock));
    gAPI.mutexUnlock           = reinterpret_cast<FnMutexUnlock>(at(off->mutexUnlock));
    gAPI.luaNewThread          = reinterpret_cast<FnLuaNewThread>(at(off->luaNewThread));
    gAPI.luaGetTop             = reinterpret_cast<FnLuaGetTop>(at(off->luaGetTop));
    gAPI.luaSetTop             = reinterpret_cast<FnLuaSetTop>(at(off->luaSetTop));
    gAPI.luaReplace            = reinterpret_cast<FnLuaReplace>(at(off->luaReplace));
    gAPI.luaToLString          = reinterpret_cast<FnLuaToLString>(at(off->luaToLString));
    gAPI.luaGetThreadData      = reinterpret_cast<FnLuaGetThreadData>(at(off->luaGetThreadData));
    gAPI.luauLoad              = reinterpret_cast<FnLuauLoad>(at(off->luauLoad));
    gAPI.opcodeTable           = reinterpret_cast<const uint8_t *>(at(off->opcodeTable));
    gAPI.setProtoCaps          = reinterpret_cast<FnSetProtoCaps>(at(off->setProtoCapabilities));
    gAPI.spawnCFunction        = reinterpret_cast<FnSpawnCFunction>(at(off->spawnCFunction));
    gAPI.sandboxThread         = reinterpret_cast<FnSandboxThread>(at(off->sandboxThread));
    gAPI.taskSpawn             = reinterpret_cast<FnTaskSpawn>(at(off->taskSpawn));
    gAPI.getSingleSurfaceApp   = reinterpret_cast<FnGetSingleSurfaceApp>(at(off->getSingleSurfaceApp));
    gAPI.singleSurfaceIsInGame = reinterpret_cast<FnSingleSurfaceIsInGame>(at(off->singleSurfaceIsInGame));
    populateEnvAPI(slide, off);
    if (!gAPI.valid()) {
        gLastAttachDiag = [NSString stringWithFormat:@"ResolvedAPI invalid slide=0x%lx ver=%s", (long)slide, off ? off->shortVersion : "nil"];
        return false;
    }
    return true;
}

static bool compileForRoblox(const char *src, size_t len, std::string &outBytecode, std::string &outError) {
    Luau::Allocator allocator;
    Luau::AstNameTable names(allocator);
    Luau::ParseOptions parseOptions;
    Luau::ParseResult parseResult = Luau::Parser::parse(src, len, names, allocator, parseOptions);
    if (!parseResult.errors.empty()) {
        const Luau::ParseError &err = parseResult.errors.front();
        outError = Luau::format(":%d: %s", err.getLocation().begin.line + 1, err.what());
        return false;
    }

    try {
        Luau::CompileOptions compileOptions;
        compileOptions.optimizationLevel = 1;
        compileOptions.debugLevel = 1;
        compileOptions.typeInfoLevel = 0;
        compileOptions.coverageLevel = 0;

        Luau::BytecodeBuilder bcb;
        bcb.setEncodeRobloxOpcodes(true);
        Luau::compileOrThrow(bcb, parseResult, names, compileOptions);
        outBytecode = bcb.getBytecode();
        return !outBytecode.empty();
    } catch (const Luau::CompileError &e) {
        outError = Luau::format(":%d: %s", e.getLocation().begin.line + 1, e.what());
        return false;
    } catch (const std::exception &e) {
        outError = e.what();
        return false;
    }
}

static lua_State *decodeGlobalState(void *scriptContext) {
    if (!scriptContext || !gAPI.off) {
        return nullptr;
    }
    const VersionOffsets *off = gAPI.off;
    for (uint32_t idx = 0; idx < 8; idx++) {
        uintptr_t encAddr = reinterpret_cast<uintptr_t>(scriptContext) +
                            off->scriptContextState0 +
                            static_cast<uintptr_t>(idx) * off->scriptContextStride;
        uint32_t rawLo = *reinterpret_cast<const uint32_t *>(encAddr);
        uint32_t rawHi = *reinterpret_cast<const uint32_t *>(encAddr + 4);
        uint32_t key = static_cast<uint32_t>(encAddr);
        uint32_t lo = off->stateUsesXor ? (rawLo ^ key) : (rawLo - key);
        uint32_t hi = off->stateUsesXor ? (rawHi ^ key) : (rawHi - key);
        uintptr_t candidate = (static_cast<uint64_t>(hi) << 32) | static_cast<uint64_t>(lo);
        if (!isPlausiblePtr(candidate)) {
            continue;
        }
        const uint8_t *rawObj = reinterpret_cast<const uint8_t *>(candidate);
        if (rawObj[1] != OVERRIDE_LUA_TTHREAD) {
            continue;
        }
        lua_State *L = reinterpret_cast<lua_State *>(candidate);
        void *ud = gAPI.luaGetThreadData(L);
        if (isPlausiblePtr(reinterpret_cast<uintptr_t>(ud))) {
            return L;
        }
        uintptr_t gPtr = *reinterpret_cast<const uintptr_t *>(rawObj + off->luaStateGlobal);
        if (isPlausiblePtr(gPtr)) {
            return L;
        }
    }
    return nullptr;
}

static void *resolveDataModelFromScriptContext(void *sc) {
    if (!sc || !gAPI.off) {
        return nullptr;
    }
    void *cur = sc;
    for (int depth = 0; depth < 16; depth++) {
        uintptr_t parent = *reinterpret_cast<const uintptr_t *>(reinterpret_cast<const uint8_t *>(cur) + gAPI.off->scriptContextParent);
        if (!isPlausiblePtr(parent)) {
            break;
        }
        cur = reinterpret_cast<void *>(parent);
    }
    if (cur != sc) {
        uintptr_t instOff = gAPI.off->dataModelInstanceOffset ? gAPI.off->dataModelInstanceOffset : 0x1F0;
        uintptr_t dmBase = reinterpret_cast<uintptr_t>(cur) - instOff;
        if (isPlausiblePtr(dmBase)) {
            int32_t t = *reinterpret_cast<const int32_t *>(reinterpret_cast<const uint8_t *>(dmBase) + gAPI.off->dataModelType);
            if (t >= 0 && t <= 5) {
                return reinterpret_cast<void *>(dmBase);
            }
        }
    }
    if (gAPI.off->scriptContextOwner != 0) {
        uintptr_t owner = *reinterpret_cast<const uintptr_t *>(reinterpret_cast<const uint8_t *>(sc) + gAPI.off->scriptContextOwner);
        if (isPlausiblePtr(owner)) {
            return reinterpret_cast<void *>(owner);
        }
    }
    return nullptr;
}

static bool isUGCGameJob(void *job, int32_t *outType = nullptr, int32_t *outSubType = nullptr) {
    if (!job || !gAPI.off) {
        return false;
    }
    uintptr_t scAddr = *reinterpret_cast<const uintptr_t *>(reinterpret_cast<const uint8_t *>(job) + gAPI.off->whsjScriptContext);
    if (!isPlausiblePtr(scAddr)) {
        return false;
    }
    void *sc = reinterpret_cast<void *>(scAddr);
    if (!decodeGlobalState(sc)) {
        return false;
    }
    void *dm = resolveDataModelFromScriptContext(sc);
    if (!isPlausiblePtr(reinterpret_cast<uintptr_t>(dm))) {
        return gAPI.off->whsjIsNonLuaApp != 0 &&
               (*reinterpret_cast<const uint8_t *>(reinterpret_cast<const uint8_t *>(job) + gAPI.off->whsjIsNonLuaApp) != 0);
    }
    int32_t dmType = -1;
    int32_t subType = -1;
    if (gAPI.off->dataModelType != 0) {
        dmType = *reinterpret_cast<const int32_t *>(reinterpret_cast<const uint8_t *>(dm) + gAPI.off->dataModelType);
    }
    if (gAPI.off->dataModelSubType != 0) {
        subType = *reinterpret_cast<const int32_t *>(reinterpret_cast<const uint8_t *>(dm) + gAPI.off->dataModelSubType);
    }
    if (outType) {
        *outType = dmType;
    }
    if (outSubType) {
        *outSubType = subType;
    }
    if (dmType == 0) {
        return true;
    }
    if (dmType == 4) {
        return subType == 1;
    }
    if (gAPI.off->whsjIsNonLuaApp != 0) {
        return *reinterpret_cast<const uint8_t *>(reinterpret_cast<const uint8_t *>(job) + gAPI.off->whsjIsNonLuaApp) != 0;
    }
    return false;
}

static bool isJobInTaskSchedulerLocked(void *targetJob) {
    if (!targetJob || !gAPI.off) {
        return false;
    }
    uintptr_t tsSlot = static_cast<uintptr_t>(gAPI.slide) + gAPI.off->taskSchedulerPtr;
    void *ts = *reinterpret_cast<void **>(tsSlot);
    if (!isPlausiblePtr(reinterpret_cast<uintptr_t>(ts))) {
        return false;
    }
    bool found = false;
    MutexGuardLayout guard{};
    void *mtx = reinterpret_cast<uint8_t *>(ts) + gAPI.off->taskSchedulerMutex;
    gAPI.mutexLock(&guard, mtx, 0);

    uintptr_t *vec = reinterpret_cast<uintptr_t *>(reinterpret_cast<uint8_t *>(ts) + gAPI.off->taskSchedulerJobs);
    uintptr_t beginAddr = vec[0];
    uintptr_t endAddr = vec[1];
    if (isPlausiblePtr(beginAddr) && endAddr > beginAddr && (endAddr - beginAddr) <= 0x100000) {
        size_t count = (endAddr - beginAddr) / 16;
        uintptr_t *entries = reinterpret_cast<uintptr_t *>(beginAddr);
        for (size_t i = 0; i < count; i++) {
            if (reinterpret_cast<void *>(entries[i * 2]) == targetJob) {
                found = true;
                break;
            }
        }
    }

    gAPI.mutexUnlock(&guard);
    return found;
}

static void *findWaitingHybridScriptsJob() {
    const VersionOffsets *off = gAPI.off;
    if (!off) {
        gLastAttachDiag = @"off=nil";
        return nullptr;
    }
    uintptr_t tsSlot = static_cast<uintptr_t>(gAPI.slide) + off->taskSchedulerPtr;
    void *ts = *reinterpret_cast<void **>(tsSlot);
    if (!isPlausiblePtr(reinterpret_cast<uintptr_t>(ts))) {
        gLastAttachDiag = [NSString stringWithFormat:@"ver=%s slide=0x%lx ts=0x%lx invalid",
                           off->shortVersion, (long)gAPI.slide, (unsigned long)ts];
        return nullptr;
    }

    uintptr_t targetVtable = static_cast<uintptr_t>(gAPI.slide) + off->whsjVtable;
    void *bestType0Job = nullptr;
    void *bestOtherUGCJob = nullptr;
    size_t jobCount = 0;
    size_t whsjHits = 0;
    size_t whsjNameHits = 0;
    size_t decodeFail = 0;
    size_t dm4Rejected = 0;
    uintptr_t sampleJobVt = 0;
    uintptr_t sampleSc = 0;
    int32_t sampleDmType = -99;
    int32_t sampleSubType = -99;
    std::string subTypesStr;
    std::string sampleNames;

    MutexGuardLayout guard{};
    void *mtx = reinterpret_cast<uint8_t *>(ts) + off->taskSchedulerMutex;
    gAPI.mutexLock(&guard, mtx, 0);

    uintptr_t *vec = reinterpret_cast<uintptr_t *>(reinterpret_cast<uint8_t *>(ts) + off->taskSchedulerJobs);
    uintptr_t beginAddr = vec[0];
    uintptr_t endAddr = vec[1];
    if (isPlausiblePtr(beginAddr) && endAddr > beginAddr && (endAddr - beginAddr) <= 0x100000) {
        jobCount = (endAddr - beginAddr) / 16;
        uintptr_t *entries = reinterpret_cast<uintptr_t *>(beginAddr);
        for (size_t i = 0; i < jobCount; i++) {
            uintptr_t jobAddr = entries[i * 2];
            if (!isPlausiblePtr(jobAddr)) {
                continue;
            }
            uintptr_t vt = *reinterpret_cast<uintptr_t *>(jobAddr);
            if (!sampleJobVt) {
                sampleJobVt = vt;
            }
            std::string jname = readJobName(jobAddr);
            if (i < 4 && !jname.empty()) {
                if (!sampleNames.empty()) sampleNames += ",";
                sampleNames += jname;
            }
            bool vtMatch = (vt == targetVtable) || (gHookedJob && reinterpret_cast<void *>(jobAddr) == gHookedJob);
            bool nameMatch = (jname == "WaitingHybridScriptsJob");
            if (!vtMatch && !nameMatch) {
                continue;
            }
            if (vtMatch) whsjHits++;
            if (nameMatch) whsjNameHits++;
            void *candidate = reinterpret_cast<void *>(jobAddr);
            uintptr_t scAddr = *reinterpret_cast<const uintptr_t *>(reinterpret_cast<const uint8_t *>(candidate) + off->whsjScriptContext);
            if (!sampleSc) sampleSc = scAddr;
            int32_t dmType = -1;
            int32_t subType = -1;
            if (!isUGCGameJob(candidate, &dmType, &subType)) {
                if (isPlausiblePtr(scAddr) && !decodeGlobalState(reinterpret_cast<void *>(scAddr))) {
                    decodeFail++;
                }
                if (dmType == 4) {
                    dm4Rejected++;
                }
                sampleDmType = dmType;
                sampleSubType = subType;
                if (!subTypesStr.empty()) subTypesStr += ",";
                subTypesStr += std::to_string(dmType) + ":" + std::to_string(subType);
                continue;
            }
            sampleDmType = dmType;
            sampleSubType = subType;
            if (dmType == 0 || (dmType == 4 && subType == 1)) {
                bestType0Job = candidate;
            } else {
                bestOtherUGCJob = candidate;
            }
        }
    }

    gAPI.mutexUnlock(&guard);
    void *result = bestType0Job ? bestType0Job : bestOtherUGCJob;
    if (!result) {
        gLastAttachDiag = [NSString stringWithFormat:@"ver=%s slide=0x%lx ts=0x%lx vec=[0x%lx..0x%lx] jobs=%zu vtHits=%zu nameHits=%zu sc=0x%lx decFail=%zu dm4=%zu dmType=%d sub=%d subs=[%s] sampVt=0x%lx names=[%s]",
                           off->shortVersion, (long)gAPI.slide, (unsigned long)ts,
                           (unsigned long)beginAddr, (unsigned long)endAddr,
                           jobCount, whsjHits, whsjNameHits, (unsigned long)sampleSc,
                           decodeFail, dm4Rejected, (int)sampleDmType, (int)sampleSubType,
                           subTypesStr.c_str(),
                           (unsigned long)(sampleJobVt ? (sampleJobVt - gAPI.slide) : 0),
                           sampleNames.c_str()];
    }
    return result;
}

static void executeOneOnVMThread(lua_State *baseState, NSString *source) {
    NSData *utf8Data = [source dataUsingEncoding:NSUTF8StringEncoding];
    if (!utf8Data || utf8Data.length == 0) {
        return;
    }

    size_t len = utf8Data.length;
    std::string bytecode;
    std::string compileErr;
    if (!compileForRoblox(static_cast<const char *>(utf8Data.bytes), len, bytecode, compileErr)) {
        NSString *msg = compileErr.empty()
            ? @"compile error"
            : [NSString stringWithUTF8String:compileErr.c_str()];
        [ModMenuManager appendLog:[NSString stringWithFormat:@"Luau compile error: %@", msg]];
        return;
    }

    int savedTop = gAPI.luaGetTop(baseState);
    lua_State *co = gAPI.luaNewThread(baseState);
    if (!co) {
        gAPI.luaSetTop(baseState, savedTop);
        [ModMenuManager appendLog:@"Execute failed: lua_newthread returned null"];
        return;
    }

    void *coExtra = gAPI.luaGetThreadData(co);
    if (isPlausiblePtr(reinterpret_cast<uintptr_t>(coExtra))) {
        *reinterpret_cast<uint32_t *>(reinterpret_cast<uint8_t *>(coExtra) + 0x30) = 8;
        *reinterpret_cast<uint64_t *>(reinterpret_cast<uint8_t *>(coExtra) + 0x38) = kFullCapabilities;
        *reinterpret_cast<uint64_t *>(reinterpret_cast<uint8_t *>(coExtra) + 0x40) = 0;
        *reinterpret_cast<uint64_t *>(reinterpret_cast<uint8_t *>(coExtra) + 0x48) = kFullCapabilities;
    }

    if (gAPI.sandboxThread && gAPI.luaReplace) {
        gAPI.sandboxThread(co);
        gAPI.luaReplace(co, OVERRIDE_LUA_GLOBALSINDEX);
    }

    OverrideAttachThreadEnv(co);

    int loadStatus = gAPI.luauLoad(co, "=Override", bytecode.data(), bytecode.size(), 0);
    if (loadStatus != 0) {
        size_t errLen = 0;
        const char *errMsg = gAPI.luaToLString(co, -1, &errLen);
        NSString *msg = errMsg
            ? [[NSString alloc] initWithBytes:errMsg length:errLen encoding:NSUTF8StringEncoding]
            : @"load error";
        gAPI.luaSetTop(co, 0);
        gAPI.luaSetTop(baseState, savedTop);
        [ModMenuManager appendLog:[NSString stringWithFormat:@"Luau load error: %@", msg]];
        return;
    }

    gAPI.setProtoCaps(co, -1, &kFullCapabilities);
    if (gAPI.taskSpawn) {
        gAPI.taskSpawn(co);
    } else {
        gAPI.spawnCFunction(co);
    }
    gAPI.luaSetTop(baseState, savedTop);
    [ModMenuManager appendLog:[NSString stringWithFormat:@"Executed (%lu bytes -> %lu bc)", (unsigned long)len, (unsigned long)bytecode.size()]];
}

static uint64_t hook_whsj_step(void *job, const void *stats) {
    FnWHSJStep orig = gOrigStep;
    uint64_t res = orig ? orig(job, stats) : 0;

    if (gInExec) {
        return res;
    }

    NSArray<NSString *> *batch = nil;
    lua_State *L = nullptr;
    void *sc = nullptr;
    {
        ScopedUnfairLock lock(&gBridgeLock);
        if (!gAttached || job != gHookedJob) {
            return res;
        }
        if (*reinterpret_cast<void **>(job) != &gCloneVtableStorage[kVtablePrefixSlots]) {
            return res;
        }
        if (!isUGCGameJob(job)) {
            return res;
        }
        sc = *reinterpret_cast<void **>(reinterpret_cast<uint8_t *>(job) + gAPI.off->whsjScriptContext);
        L = decodeGlobalState(sc);
        if (!L) {
            return res;
        }
        gScriptContext = sc;
        gGlobalState = L;
        if (gExecQueue && gExecQueue.count > 0) {
            batch = [gExecQueue copy];
            [gExecQueue removeAllObjects];
        }
    }

    gInExec = true;
    @autoreleasepool {
        ensureEnvRegistered(L, sc);
        OverridePumpEnvFrame(L);
        if (batch) {
            for (NSString *src in batch) {
                executeOneOnVMThread(L, src);
            }
        }
    }
    gInExec = false;
    return res;
}

static void detachLocked(bool clearQueue) {
    if (gHookedJob && gOrigVtable && isJobInTaskSchedulerLocked(gHookedJob)) {
        void ***vtSlot = reinterpret_cast<void ***>(gHookedJob);
        if (*vtSlot == &gCloneVtableStorage[kVtablePrefixSlots]) {
            *vtSlot = gOrigVtable;
        }
    }
    gHookedJob = nullptr;
    gOrigVtable = nullptr;
    gOrigStep = nullptr;
    gScriptContext = nullptr;
    gGlobalState = nullptr;
    gAttached = false;
    if (clearQueue) {
        if (gExecQueue) {
            [gExecQueue removeAllObjects];
        }
        if (gRegisteredEnvState != nullptr) {
            OverrideResetEnvAPI();
            gRegisteredEnvState = nullptr;
        }
    }
}

static bool isInGameSessionInternal() {
    if (!resolveRobloxLib()) {
        return false;
    }
    if (gAPI.getSingleSurfaceApp && gAPI.singleSurfaceIsInGame) {
        void *app = gAPI.getSingleSurfaceApp();
        if (isPlausiblePtr(reinterpret_cast<uintptr_t>(app))) {
            void *impl = *reinterpret_cast<void **>(reinterpret_cast<uint8_t *>(app) + 8);
            if (isPlausiblePtr(reinterpret_cast<uintptr_t>(impl)) && gAPI.singleSurfaceIsInGame(app)) {
                return true;
            }
        }
    }
    return findWaitingHybridScriptsJob() != nullptr;
}

static bool attachLocked() {
    if (!resolveRobloxLib()) {
        return false;
    }

    void *job = findWaitingHybridScriptsJob();
    if (!job) {
        if (gHookedJob || gAttached) {
            detachLocked(false);
        }
        return false;
    }

    void *sc = *reinterpret_cast<void **>(reinterpret_cast<uint8_t *>(job) + gAPI.off->whsjScriptContext);
    if (!isPlausiblePtr(reinterpret_cast<uintptr_t>(sc))) {
        return false;
    }

    lua_State *L = decodeGlobalState(sc);
    if (!L) {
        return false;
    }

    if (gAttached && gHookedJob == job) {
        gScriptContext = sc;
        gGlobalState = L;
        return true;
    }

    if (gHookedJob && gHookedJob != job) {
        detachLocked(false);
    }

    void ***vtSlot = reinterpret_cast<void ***>(job);
    void **curVt = *vtSlot;
    if (!isPlausiblePtr(reinterpret_cast<uintptr_t>(curVt))) {
        return false;
    }

    gScriptContext = sc;
    gGlobalState = L;
    gAttached = true;

    if (curVt != &gCloneVtableStorage[kVtablePrefixSlots]) {
        memcpy(gCloneVtableStorage,
               curVt - kVtablePrefixSlots,
               (kVtablePrefixSlots + kVtableCopySlots) * sizeof(void *));
        gOrigVtable = curVt;
        gOrigStep = reinterpret_cast<FnWHSJStep>(curVt[kWHSJStepSlot]);
        gCloneVtableStorage[kVtablePrefixSlots + kWHSJStepSlot] = reinterpret_cast<void *>(&hook_whsj_step);
        gHookedJob = job;
        __atomic_thread_fence(__ATOMIC_RELEASE);
        *vtSlot = &gCloneVtableStorage[kVtablePrefixSlots];
        [ModMenuManager appendLog:[NSString stringWithFormat:@"WHSJ hooked job=0x%lx sc=0x%lx L=0x%lx",
                                   (unsigned long)job, (unsigned long)sc, (unsigned long)L]];
    }
    return true;
}

static void schedulePendingAttachRetry(NSInteger remaining) {
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.25 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        bool attached = false;
        bool hasPending = false;
        bool inGame = false;
        {
            ScopedUnfairLock lock(&gBridgeLock);
            hasPending = gExecQueue && gExecQueue.count > 0;
            if (!hasPending) {
                gPendingRetryScheduled = false;
                return;
            }
            attached = attachLocked();
            if (attached) {
                gPendingRetryScheduled = false;
                return;
            }
            inGame = isInGameSessionInternal();
            if (remaining <= 0 || !inGame) {
                gPendingRetryScheduled = false;
            }
        }
        if (!attached && hasPending && remaining > 0 && inGame) {
            schedulePendingAttachRetry(remaining - 1);
        } else if (!attached && hasPending) {
            [ModMenuManager appendLog:[NSString stringWithFormat:@"Execute failed: VM not attached (%@)", gLastAttachDiag ?: @"session ended"]];
        }
    });
}

}

@implementation OverrideScriptBridge

+ (instancetype)shared {
    static OverrideScriptBridge *instance = nil;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        instance = [[OverrideScriptBridge alloc] init];
    });
    return instance;
}

- (BOOL)attach {
    ScopedUnfairLock lock(&gBridgeLock);
    return attachLocked() ? YES : NO;
}

- (void)detach {
    ScopedUnfairLock lock(&gBridgeLock);
    detachLocked(true);
    gPendingRetryScheduled = false;
}

- (BOOL)isAttached {
    ScopedUnfairLock lock(&gBridgeLock);
    return attachLocked() ? YES : NO;
}

- (BOOL)isInGameSession {
    ScopedUnfairLock lock(&gBridgeLock);
    return isInGameSessionInternal() ? YES : NO;
}

- (BOOL)executeSource:(NSString *)source error:(NSString * _Nullable * _Nullable)errorOut {
    if (!source || source.length == 0) {
        if (errorOut) {
            *errorOut = @"Empty script source";
        }
        return NO;
    }

    bool needsRetry = false;
    {
        ScopedUnfairLock lock(&gBridgeLock);
        if (!attachLocked()) {
            if (!isInGameSessionInternal()) {
                if (errorOut) {
                    *errorOut = @"Luau VM not ready yet — join a game session first";
                }
                return NO;
            }
            [queueLocked() addObject:[source copy]];
            if (!gPendingRetryScheduled) {
                gPendingRetryScheduled = true;
                needsRetry = true;
            }
        } else {
            [queueLocked() addObject:[source copy]];
        }
    }

    if (needsRetry) {
        schedulePendingAttachRetry(40);
    }
    return YES;
}

- (nullable NSString *)lastAttachDiagnostic {
    ScopedUnfairLock lock(&gBridgeLock);
    return gLastAttachDiag;
}

@end
