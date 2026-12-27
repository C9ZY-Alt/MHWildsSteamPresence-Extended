#include "steam_presence.hpp"

#include <windows.h>

#include <algorithm>
#include <cstdio>
#include <cstring>
#include <fstream>
#include <vector>

namespace mhwilds_presence {

namespace {

constexpr uint32_t kProtoMask = 0x80000000U;
constexpr uint32_t kEMsgClientGamesPlayedWithDataBlob = 5410U; // 0x1522
constexpr uint32_t kEMsgClientRichPresenceUpload = 7501U;      // 0x1D4D

// Expected vtable slot indices verified against steamclient64.dll RTTI on disk.
constexpr uint32_t kSlotSharedAlloc = 0;
constexpr uint32_t kSlotSharedRelease = 1;
constexpr uint32_t kSlotSharedSend = 2;

constexpr uint32_t kSlotClientGetFriends = 13;          // 0x0D (offset 0x68)
constexpr uint32_t kSlotClientGetSharedConn = 69;       // 0x45 (offset 0x228)

constexpr uint32_t kSlotFriendsGetGamePlayed = 23;      // 0x17 (offset 0xB8)
constexpr uint32_t kSlotFriendsGetGameExtraInfo = 24;   // 0x18 (offset 0xC0)

struct FriendGameInfo {
    uint64_t game_id = 0;
    uint32_t game_ip = 0;
    uint16_t game_port = 0;
    uint16_t query_port = 0;
    uint64_t lobby_steam_id = 0;
};
static_assert(sizeof(FriendGameInfo) == 24, "FriendGameInfo must be 24 bytes");

using CreateInterfaceFn = void*(__cdecl*)(const char* name, int* return_code);
using SteamBGetCallbackFn = bool(__cdecl*)(int32_t pipe, void* callback_msg);
using SteamFreeLastCallbackFn = void(__cdecl*)(int32_t pipe);

using CreateSteamPipeFn = int32_t(__fastcall*)(void* self);
using ReleaseSteamPipeFn = bool(__fastcall*)(void* self, int32_t pipe);
using ConnectGlobalUserFn = int32_t(__fastcall*)(void* self, int32_t pipe);
using ReleaseUserFn = void(__fastcall*)(void* self, int32_t pipe, int32_t user);

using GetIClientFriendsFn = void*(__fastcall*)(void* self, int32_t user, int32_t pipe);
using GetIClientSharedConnectionFn = void*(__fastcall*)(void* self, int32_t user, int32_t pipe);

using AllocSharedConnFn = uint32_t(__fastcall*)(void* self);
using ReleaseSharedConnFn = void(__fastcall*)(void* self, uint32_t hconn);
using SendMessageFn = bool(__fastcall*)(void* self, uint32_t hconn, const void* buf, uint32_t len);

using GetFriendGamePlayedFn = bool(__fastcall*)(void* self, uint64_t steam_id, FriendGameInfo* out_info);
using GetFriendGameExtraInfoFn = const char*(__fastcall*)(void* self, uint64_t steam_id);

struct PeSection {
    uint32_t virtual_address = 0;
    uint32_t virtual_size = 0;
    uint32_t raw_offset = 0;
    uint32_t raw_size = 0;
};

struct PeImage {
    std::vector<uint8_t> bytes;
    std::vector<PeSection> sections;
    uint64_t image_base = 0;

    bool Parse() {
        if (bytes.size() < 0x100) {
            return false;
        }
        uint32_t e_lfanew = 0;
        std::memcpy(&e_lfanew, bytes.data() + 0x3C, sizeof(e_lfanew));
        if (static_cast<size_t>(e_lfanew) + 0x18 > bytes.size()) {
            return false;
        }
        uint32_t pe_sig = 0;
        std::memcpy(&pe_sig, bytes.data() + e_lfanew, sizeof(pe_sig));
        if (pe_sig != 0x00004550U) {
            return false;
        }
        uint16_t machine = 0;
        std::memcpy(&machine, bytes.data() + e_lfanew + 4, sizeof(machine));
        if (machine != 0x8664U) {
            return false;
        }
        uint16_t num_sections = 0;
        uint16_t opt_header_size = 0;
        std::memcpy(&num_sections, bytes.data() + e_lfanew + 6, sizeof(num_sections));
        std::memcpy(&opt_header_size, bytes.data() + e_lfanew + 20, sizeof(opt_header_size));

        const size_t opt_off = static_cast<size_t>(e_lfanew) + 0x18;
        if (opt_off + 0x20 > bytes.size()) {
            return false;
        }
        uint16_t magic = 0;
        std::memcpy(&magic, bytes.data() + opt_off, sizeof(magic));
        if (magic != 0x020BU) {
            return false;
        }
        std::memcpy(&image_base, bytes.data() + opt_off + 0x18, sizeof(image_base));

        const size_t sec_table_off = opt_off + opt_header_size;
        if (sec_table_off + static_cast<size_t>(num_sections) * 40 > bytes.size()) {
            return false;
        }
        sections.clear();
        sections.reserve(num_sections);
        for (uint16_t i = 0; i < num_sections; ++i) {
            const uint8_t* p = bytes.data() + sec_table_off + static_cast<size_t>(i) * 40;
            PeSection s{};
            std::memcpy(&s.virtual_size, p + 8, 4);
            std::memcpy(&s.virtual_address, p + 12, 4);
            std::memcpy(&s.raw_size, p + 16, 4);
            std::memcpy(&s.raw_offset, p + 20, 4);
            sections.push_back(s);
        }
        return !sections.empty();
    }

    bool RawToRva(size_t raw_off, size_t span, uint32_t& out_rva) const {
        for (const auto& s : sections) {
            const size_t sec_end = static_cast<size_t>(s.raw_offset) + s.raw_size;
            if (raw_off >= s.raw_offset && raw_off + span <= sec_end) {
                out_rva = s.virtual_address + static_cast<uint32_t>(raw_off - s.raw_offset);
                return true;
            }
        }
        return false;
    }

    std::vector<size_t> FindAllBytes(const uint8_t* needle, size_t needle_len) const {
        std::vector<size_t> matches;
        if (!needle || needle_len == 0 || needle_len > bytes.size()) {
            return matches;
        }
        const uint8_t* begin = bytes.data();
        const uint8_t* end = begin + bytes.size();
        const uint8_t* cur = begin;
        while (cur <= end - needle_len) {
            const void* hit = std::memchr(cur, needle[0], static_cast<size_t>(end - cur - needle_len + 1));
            if (!hit) {
                break;
            }
            const auto* p = static_cast<const uint8_t*>(hit);
            if (std::memcmp(p, needle, needle_len) == 0) {
                matches.push_back(static_cast<size_t>(p - begin));
            }
            cur = p + 1;
        }
        return matches;
    }

    bool LocateVtableSlotRvas(const std::string& mangled_rtti_name,
                              const std::vector<uint32_t>& slots,
                              std::vector<uint32_t>& out_rvas) const {
        if (slots.empty()) {
            return false;
        }
        uint32_t max_slot = *std::max_element(slots.begin(), slots.end());
        const size_t required_vtable_bytes = static_cast<size_t>(max_slot + 2) * sizeof(uint64_t);

        const auto td_name_hits = FindAllBytes(
            reinterpret_cast<const uint8_t*>(mangled_rtti_name.c_str()),
            mangled_rtti_name.size() + 1);

        bool found_one = false;
        std::vector<uint32_t> candidate_rvas;

        for (size_t name_off : td_name_hits) {
            if (name_off < 16) {
                continue;
            }
            const size_t td_off = name_off - 16;
            uint32_t td_rva = 0;
            if (!RawToRva(td_off, 16, td_rva)) {
                continue;
            }

            uint8_t td_rva_bytes[4];
            std::memcpy(td_rva_bytes, &td_rva, 4);
            const auto col_field_hits = FindAllBytes(td_rva_bytes, 4);

            for (size_t col_td_off : col_field_hits) {
                if (col_td_off < 12) {
                    continue;
                }
                const size_t col_off = col_td_off - 12;
                if (col_off + 24 > bytes.size()) {
                    continue;
                }
                uint32_t sig = 0, offset = 0, pself = 0;
                std::memcpy(&sig, bytes.data() + col_off + 0, 4);
                std::memcpy(&offset, bytes.data() + col_off + 4, 4);
                std::memcpy(&pself, bytes.data() + col_off + 20, 4);
                if (sig != 1 || offset != 0) {
                    continue;
                }
                uint32_t col_rva = 0;
                if (!RawToRva(col_off, 24, col_rva) || pself != col_rva) {
                    continue;
                }

                const uint64_t col_va = image_base + col_rva;
                uint8_t col_va_bytes[8];
                std::memcpy(col_va_bytes, &col_va, 8);
                const auto meta_hits = FindAllBytes(col_va_bytes, 8);

                for (size_t meta_off : meta_hits) {
                    if ((meta_off & 7U) != 0) {
                        continue;
                    }
                    if (meta_off + required_vtable_bytes > bytes.size()) {
                        continue;
                    }
                    uint32_t dummy_rva = 0;
                    if (!RawToRva(meta_off, required_vtable_bytes, dummy_rva)) {
                        continue;
                    }

                    candidate_rvas.clear();
                    bool valid = true;
                    for (uint32_t slot : slots) {
                        const size_t fn_ptr_off = meta_off + sizeof(uint64_t) + static_cast<size_t>(slot) * sizeof(uint64_t);
                        uint64_t fn_va = 0;
                        std::memcpy(&fn_va, bytes.data() + fn_ptr_off, sizeof(fn_va));
                        if (fn_va < image_base || fn_va - image_base > 0xFFFFFFFFULL) {
                            valid = false;
                            break;
                        }
                        candidate_rvas.push_back(static_cast<uint32_t>(fn_va - image_base));
                    }

                    if (valid && candidate_rvas.size() == slots.size()) {
                        if (found_one) {
                            return false;
                        }
                        found_one = true;
                        out_rvas = candidate_rvas;
                    }
                }
            }
        }

        return found_one;
    }
};

void AppendVarint(std::vector<uint8_t>& out, uint64_t v) {
    while (v > 0x7FULL) {
        out.push_back(static_cast<uint8_t>((v & 0x7FULL) | 0x80ULL));
        v >>= 7;
    }
    out.push_back(static_cast<uint8_t>(v));
}

void AppendLe32(std::vector<uint8_t>& out, uint32_t v) {
    uint8_t b[4];
    std::memcpy(b, &v, 4);
    out.insert(out.end(), b, b + 4);
}

void AppendLe64(std::vector<uint8_t>& out, uint64_t v) {
    uint8_t b[8];
    std::memcpy(b, &v, 8);
    out.insert(out.end(), b, b + 8);
}

void AppendBytes(std::vector<uint8_t>& out, const void* data, size_t len) {
    const auto* p = static_cast<const uint8_t*>(data);
    out.insert(out.end(), p, p + len);
}

bool ReadRegistryString(HKEY root, const wchar_t* subkey, const wchar_t* value_name, std::wstring& out) {
    wchar_t buf[1024]{};
    DWORD bytes = sizeof(buf);
    const LSTATUS st = RegGetValueW(root, subkey, value_name, RRF_RT_REG_SZ, nullptr, buf, &bytes);
    if (st != ERROR_SUCCESS) {
        return false;
    }
    out.assign(buf);
    return !out.empty();
}

bool ReadRegistryDword(HKEY root, const wchar_t* subkey, const wchar_t* value_name, uint32_t& out) {
    DWORD val = 0;
    DWORD bytes = sizeof(val);
    const LSTATUS st = RegGetValueW(root, subkey, value_name, RRF_RT_REG_DWORD, nullptr, &val, &bytes);
    if (st != ERROR_SUCCESS) {
        return false;
    }
    out = static_cast<uint32_t>(val);
    return true;
}

bool ReadFileBytes(const std::wstring& path, std::vector<uint8_t>& out) {
    std::ifstream ifs(path, std::ios::binary | std::ios::ate);
    if (!ifs.is_open()) {
        return false;
    }
    const std::streamoff size = ifs.tellg();
    if (size <= 0) {
        return false;
    }
    ifs.seekg(0, std::ios::beg);
    out.resize(static_cast<size_t>(size));
    return static_cast<bool>(ifs.read(reinterpret_cast<char*>(out.data()), size));
}

template <typename Fn>
Fn VerifiedSlot(void* iface, uint32_t slot, HMODULE mod, uint32_t expected_rva) {
    if (!iface) {
        return nullptr;
    }
    auto** vtable = *reinterpret_cast<void***>(iface);
    if (!vtable) {
        return nullptr;
    }
    void* runtime_fn = vtable[slot];
    auto* expected_fn = reinterpret_cast<uint8_t*>(mod) + expected_rva;
    if (runtime_fn != expected_fn) {
        return nullptr;
    }
    return reinterpret_cast<Fn>(runtime_fn);
}

} // namespace

std::string TruncateUtf8Bytes(const std::string& input, size_t max_bytes) {
    if (input.size() <= max_bytes) {
        return input;
    }
    size_t cut = max_bytes;
    while (cut > 0 && (static_cast<uint8_t>(input[cut]) & 0xC0U) == 0x80U) {
        --cut;
    }
    return input.substr(0, cut);
}

struct SteamPresenceClient::Impl {
    HMODULE steamclient = nullptr;
    void* steam_client = nullptr;
    void* client_engine = nullptr;
    void* shared_conn = nullptr;
    void* client_friends = nullptr;

    int32_t pipe = 0;
    int32_t user = 0;
    uint32_t hconn = 0;

    void* callback_buf = nullptr;

    CreateSteamPipeFn fn_create_pipe = nullptr;
    ReleaseSteamPipeFn fn_release_pipe = nullptr;
    ConnectGlobalUserFn fn_connect_user = nullptr;
    ReleaseUserFn fn_release_user = nullptr;

    AllocSharedConnFn fn_alloc_shared = nullptr;
    ReleaseSharedConnFn fn_release_shared = nullptr;
    SendMessageFn fn_send_message = nullptr;

    GetFriendGamePlayedFn fn_get_game_played = nullptr;
    GetFriendGameExtraInfoFn fn_get_game_extra_info = nullptr;

    SteamBGetCallbackFn fn_bget_callback = nullptr;
    SteamFreeLastCallbackFn fn_free_callback = nullptr;
};

SteamPresenceClient::SteamPresenceClient(uint64_t app_id)
    : app_id_(app_id), impl_(new Impl()) {}

SteamPresenceClient::~SteamPresenceClient() {
    Shutdown();
    delete impl_;
    impl_ = nullptr;
}

void SteamPresenceClient::SetLogger(LogCallback logger) {
    logger_ = std::move(logger);
}

void SteamPresenceClient::Log(const std::string& msg) const {
    if (logger_) {
        logger_(msg);
    }
}

void SteamPresenceClient::SetError(const std::string& msg) {
    last_error_ = msg;
    Log("!steam: " + msg);
}

bool SteamPresenceClient::Initialize() {
    if (ready_ && impl_->shared_conn && impl_->fn_send_message) {
        return true;
    }
    Shutdown();
    last_error_.clear();

    std::wstring steam_path;
    if (!ReadRegistryString(HKEY_CURRENT_USER, L"Software\\Valve\\Steam", L"SteamPath", steam_path)) {
        SetError("SteamPath not found in registry");
        return false;
    }
    std::replace(steam_path.begin(), steam_path.end(), L'/', L'\\');
    const std::wstring dll_path = steam_path + L"\\steamclient64.dll";

    PeImage pe{};
    if (!ReadFileBytes(dll_path, pe.bytes) || !pe.Parse()) {
        SetError("cannot read steamclient64.dll");
        return false;
    }

    std::vector<uint32_t> shared_rvas;
    std::vector<uint32_t> client_rvas;
    std::vector<uint32_t> friends_rvas;
    if (!pe.LocateVtableSlotRvas(".?AVIClientSharedConnectionMap@@",
                                 {kSlotSharedAlloc, kSlotSharedRelease, kSlotSharedSend},
                                 shared_rvas) ||
        !pe.LocateVtableSlotRvas(".?AVCSteamClient@@",
                                 {kSlotClientGetFriends, kSlotClientGetSharedConn},
                                 client_rvas) ||
        !pe.LocateVtableSlotRvas(".?AVIClientFriendsMap@@",
                                 {kSlotFriendsGetGamePlayed, kSlotFriendsGetGameExtraInfo},
                                 friends_rvas)) {
        SetError("cannot locate Steam presence interfaces in steamclient64.dll (version not supported)");
        return false;
    }

    HMODULE mod = LoadLibraryExW(
        dll_path.c_str(),
        nullptr,
        LOAD_LIBRARY_SEARCH_DLL_LOAD_DIR | LOAD_LIBRARY_SEARCH_DEFAULT_DIRS);
    if (!mod) {
        SetError("LoadLibraryExW(steamclient64.dll) failed");
        return false;
    }
    impl_->steamclient = mod;

    auto create_iface = reinterpret_cast<CreateInterfaceFn>(GetProcAddress(mod, "CreateInterface"));
    auto bget_cb = reinterpret_cast<SteamBGetCallbackFn>(GetProcAddress(mod, "Steam_BGetCallback"));
    auto free_cb = reinterpret_cast<SteamFreeLastCallbackFn>(GetProcAddress(mod, "Steam_FreeLastCallback"));
    if (!create_iface || !bget_cb || !free_cb) {
        SetError("steamclient64.dll exports missing");
        Shutdown();
        return false;
    }
    impl_->fn_bget_callback = bget_cb;
    impl_->fn_free_callback = free_cb;

    impl_->steam_client = create_iface("SteamClient020", nullptr);
    impl_->client_engine = create_iface("CLIENTENGINE_INTERFACE_VERSION005", nullptr);
    if (!impl_->steam_client || !impl_->client_engine) {
        SetError("SteamClient020 / CLIENTENGINE_INTERFACE_VERSION005 unavailable");
        Shutdown();
        return false;
    }

    auto** client_vtable = *reinterpret_cast<void***>(impl_->steam_client);
    if (!client_vtable) {
        SetError("SteamClient vtable null");
        Shutdown();
        return false;
    }
    impl_->fn_create_pipe = reinterpret_cast<CreateSteamPipeFn>(client_vtable[0]);
    impl_->fn_release_pipe = reinterpret_cast<ReleaseSteamPipeFn>(client_vtable[1]);
    impl_->fn_connect_user = reinterpret_cast<ConnectGlobalUserFn>(client_vtable[2]);
    impl_->fn_release_user = reinterpret_cast<ReleaseUserFn>(client_vtable[4]);

    impl_->pipe = impl_->fn_create_pipe(impl_->steam_client);
    if (impl_->pipe == 0) {
        SetError("Steam CreatePipe failed (Steam not running?)");
        Shutdown();
        return false;
    }

    impl_->user = impl_->fn_connect_user(impl_->steam_client, impl_->pipe);
    if (impl_->user == 0) {
        SetError("Steam ConnectUser failed (not signed in?)");
        Shutdown();
        return false;
    }

    auto fn_get_friends = VerifiedSlot<GetIClientFriendsFn>(
        impl_->client_engine, kSlotClientGetFriends, mod, client_rvas[0]);
    auto fn_get_shared = VerifiedSlot<GetIClientSharedConnectionFn>(
        impl_->client_engine, kSlotClientGetSharedConn, mod, client_rvas[1]);
    if (!fn_get_friends || !fn_get_shared) {
        SetError("CSteamClient presence interface slots mismatch");
        Shutdown();
        return false;
    }

    impl_->client_friends = fn_get_friends(impl_->client_engine, impl_->user, impl_->pipe);
    impl_->shared_conn = fn_get_shared(impl_->client_engine, impl_->user, impl_->pipe);
    if (!impl_->client_friends || !impl_->shared_conn) {
        SetError("Steam shared/friends interfaces unavailable");
        Shutdown();
        return false;
    }

    impl_->fn_alloc_shared = VerifiedSlot<AllocSharedConnFn>(
        impl_->shared_conn, kSlotSharedAlloc, mod, shared_rvas[0]);
    impl_->fn_release_shared = VerifiedSlot<ReleaseSharedConnFn>(
        impl_->shared_conn, kSlotSharedRelease, mod, shared_rvas[1]);
    impl_->fn_send_message = VerifiedSlot<SendMessageFn>(
        impl_->shared_conn, kSlotSharedSend, mod, shared_rvas[2]);
    impl_->fn_get_game_played = VerifiedSlot<GetFriendGamePlayedFn>(
        impl_->client_friends, kSlotFriendsGetGamePlayed, mod, friends_rvas[0]);
    impl_->fn_get_game_extra_info = VerifiedSlot<GetFriendGameExtraInfoFn>(
        impl_->client_friends, kSlotFriendsGetGameExtraInfo, mod, friends_rvas[1]);

    if (!impl_->fn_alloc_shared || !impl_->fn_release_shared || !impl_->fn_send_message ||
        !impl_->fn_get_game_played || !impl_->fn_get_game_extra_info) {
        SetError("Steam interface slots do not match the located on-disk methods");
        Shutdown();
        return false;
    }

    uint32_t active_user = 0;
    if (!ReadRegistryDword(HKEY_CURRENT_USER, L"Software\\Valve\\Steam\\ActiveProcess", L"ActiveUser", active_user) ||
        active_user == 0) {
        SetError("Steam ActiveUser not found (not signed in?)");
        Shutdown();
        return false;
    }
    account_id_ = active_user;
    steam_id_ = 0x0110000100000000ULL + static_cast<uint64_t>(active_user);

    impl_->callback_buf = HeapAlloc(GetProcessHeap(), HEAP_ZERO_MEMORY, 64);
    if (!impl_->callback_buf) {
        SetError("callback buffer allocation failed");
        Shutdown();
        return false;
    }

    impl_->hconn = impl_->fn_alloc_shared(impl_->shared_conn);
    if (impl_->hconn == 0) {
        SetError("Steam AllocateSharedConnection failed");
        Shutdown();
        return false;
    }

    PumpCallbacks();
    ready_ = true;
    Log("steam presence ready: steamid=" + std::to_string(steam_id_) +
        " app=" + std::to_string(app_id_) + " slots ok");
    return true;
}

void SteamPresenceClient::Shutdown() {
    ready_ = false;
    if (!impl_) {
        return;
    }

    if (impl_->shared_conn && impl_->fn_release_shared && impl_->hconn != 0) {
        PumpCallbacks();
        impl_->fn_release_shared(impl_->shared_conn, impl_->hconn);
        impl_->hconn = 0;
    }

    if (impl_->steam_client && impl_->pipe != 0 && impl_->fn_release_pipe) {
        if (impl_->user != 0 && impl_->fn_release_user) {
            impl_->fn_release_user(impl_->steam_client, impl_->pipe, impl_->user);
        }
        impl_->fn_release_pipe(impl_->steam_client, impl_->pipe);
    }
    impl_->pipe = 0;
    impl_->user = 0;

    if (impl_->callback_buf) {
        HeapFree(GetProcessHeap(), 0, impl_->callback_buf);
        impl_->callback_buf = nullptr;
    }

    impl_->steam_client = nullptr;
    impl_->client_engine = nullptr;
    impl_->shared_conn = nullptr;
    impl_->client_friends = nullptr;
    impl_->fn_create_pipe = nullptr;
    impl_->fn_release_pipe = nullptr;
    impl_->fn_connect_user = nullptr;
    impl_->fn_release_user = nullptr;
    impl_->fn_alloc_shared = nullptr;
    impl_->fn_release_shared = nullptr;
    impl_->fn_send_message = nullptr;
    impl_->fn_get_game_played = nullptr;
    impl_->fn_get_game_extra_info = nullptr;
    impl_->fn_bget_callback = nullptr;
    impl_->fn_free_callback = nullptr;
}

void SteamPresenceClient::PumpCallbacks() {
    if (!impl_ || !impl_->fn_bget_callback || !impl_->fn_free_callback ||
        impl_->pipe == 0 || !impl_->callback_buf) {
        return;
    }
    for (int i = 0; i < 1024; ++i) {
        if (!impl_->fn_bget_callback(impl_->pipe, impl_->callback_buf)) {
            break;
        }
        impl_->fn_free_callback(impl_->pipe);
    }
}

uint64_t SteamPresenceClient::GetLocalDisplayedAppId() const {
    if (!impl_ || !impl_->client_friends || !impl_->fn_get_game_played || steam_id_ == 0) {
        return 0;
    }
    FriendGameInfo info{};
    if (!impl_->fn_get_game_played(impl_->client_friends, steam_id_, &info)) {
        return 0;
    }
    return info.game_id;
}

uint64_t SteamPresenceClient::GetLocalLobbySteamId() const {
    if (!impl_ || !impl_->client_friends || !impl_->fn_get_game_played || steam_id_ == 0) {
        return 0;
    }
    FriendGameInfo info{};
    if (!impl_->fn_get_game_played(impl_->client_friends, steam_id_, &info)) {
        return 0;
    }
    if (info.game_id != 0 && info.game_id != app_id_) {
        return 0;
    }
    return info.lobby_steam_id;
}

std::string SteamPresenceClient::GetLocalDisplayedTitle() const {
    if (!impl_ || !impl_->client_friends || !impl_->fn_get_game_extra_info || steam_id_ == 0) {
        return {};
    }
    const char* s = impl_->fn_get_game_extra_info(impl_->client_friends, steam_id_);
    if (!s) {
        return {};
    }
    size_t len = 0;
    while (len < 4096 && s[len] != '\0') {
        ++len;
    }
    return std::string(s, len);
}

bool SteamPresenceClient::SetGameTitle(const std::string& title_utf8) {
    if (!ready_ || !impl_->shared_conn || !impl_->fn_send_message || impl_->hconn == 0) {
        SetError("not initialized");
        return false;
    }

    // Query Steam's current FriendGameInfo BEFORE sending so we both:
    // 1. Refuse to overwrite if another Steam game is displayed;
    // 2. Preserve the active Steam lobby_steam_id inside game_data_blob so
    //    teammates can still search/join our online lobby and see "Join Game".
    FriendGameInfo current_info{};
    const bool has_game_info =
        (impl_->client_friends && impl_->fn_get_game_played && steam_id_ != 0)
            ? impl_->fn_get_game_played(impl_->client_friends, steam_id_, &current_info)
            : false;

    if (has_game_info && current_info.game_id != 0 && current_info.game_id != app_id_) {
        SetError("another game is currently displayed by Steam; leaving it untouched");
        return false;
    }

    const uint64_t lobby_steam_id = has_game_info ? current_info.lobby_steam_id : 0ULL;

    const std::string truncated = TruncateUtf8Bytes(title_utf8, kSteamExtraInfoMaxBytes);
    if (truncated.empty()) {
        SetError("empty title");
        return false;
    }

    // Preserve Steam lobby association via binary KeyValues blob ("game_data" { "lobby" "<id>" })
    std::vector<uint8_t> game_data_blob;
    if (lobby_steam_id != 0) {
        char lobby_str[32]{};
        std::snprintf(lobby_str, sizeof(lobby_str), "%llu", static_cast<unsigned long long>(lobby_steam_id));
        const size_t lobby_len = std::strlen(lobby_str);
        game_data_blob.reserve(24 + lobby_len);
        game_data_blob.push_back(0x00); // TYPE_NONE (root section)
        AppendBytes(game_data_blob, "game_data", 10);
        game_data_blob.push_back(0x01); // TYPE_STRING
        AppendBytes(game_data_blob, "lobby", 6);
        AppendBytes(game_data_blob, lobby_str, lobby_len + 1);
        game_data_blob.push_back(0x08); // TYPE_END (game_data)
        game_data_blob.push_back(0x08); // TYPE_END (root)
    }

    std::vector<uint8_t> game_played;
    game_played.reserve(truncated.size() + game_data_blob.size() + 48);

    // field 2 (game_id, fixed64): tag 0x11
    game_played.push_back(0x11);
    AppendLe64(game_played, app_id_);

    // field 8 (game_data_blob, bytes): tag 0x42 — preserves Steam lobby online/joinable state
    if (!game_data_blob.empty()) {
        game_played.push_back(0x42);
        AppendVarint(game_played, game_data_blob.size());
        AppendBytes(game_played, game_data_blob.data(), game_data_blob.size());
    }

    // field 7 (game_extra_info, string): tag 0x3A
    game_played.push_back(0x3A);
    AppendVarint(game_played, truncated.size());
    AppendBytes(game_played, truncated.data(), truncated.size());

    // field 9 (process_id, uint32): tag 0x48
    game_played.push_back(0x48);
    AppendVarint(game_played, static_cast<uint64_t>(GetCurrentProcessId()));

    // field 11 (game_flags, uint32): tag 0x58 -> 1
    game_played.push_back(0x58);
    game_played.push_back(0x01);

    // field 12 (owner_id, uint32): tag 0x60 -> active Steam account ID
    if (account_id_ != 0) {
        game_played.push_back(0x60);
        AppendVarint(game_played, static_cast<uint64_t>(account_id_));
    }

    std::vector<uint8_t> packet;
    packet.reserve(game_played.size() + 32);
    AppendLe32(packet, kEMsgClientGamesPlayedWithDataBlob | kProtoMask);
    AppendLe32(packet, 0U);
    packet.push_back(0x0A); // field 1 (games_played)
    AppendVarint(packet, game_played.size());
    AppendBytes(packet, game_played.data(), game_played.size());

    // outer field 2 (client_os_type, uint32): tag 0x10 -> 16 (k_EOSTypeWin10)
    packet.push_back(0x10);
    packet.push_back(0x10);

    if (!impl_->fn_send_message(impl_->shared_conn,
                                impl_->hconn,
                                packet.data(),
                                static_cast<uint32_t>(packet.size()))) {
        SetError("Steam SendMessage returned false");
        return false;
    }
    return true;
}

bool SteamPresenceClient::UploadRichPresence(const std::vector<std::pair<std::string, std::string>>& kv_pairs) {
    if (!ready_ || !impl_->shared_conn || !impl_->fn_send_message || impl_->hconn == 0) {
        SetError("not initialized");
        return false;
    }

    const uint64_t displayed_app = GetLocalDisplayedAppId();
    if (displayed_app != 0 && displayed_app != app_id_) {
        SetError("another game is currently displayed by Steam; leaving it untouched");
        return false;
    }

    std::vector<uint8_t> kv;
    kv.reserve(64);
    kv.push_back(0x00);
    kv.push_back('R');
    kv.push_back('P');
    kv.push_back(0x00);
    for (const auto& [k, v] : kv_pairs) {
        kv.push_back(0x01);
        AppendBytes(kv, k.data(), k.size());
        kv.push_back(0x00);
        AppendBytes(kv, v.data(), v.size());
        kv.push_back(0x00);
    }
    kv.push_back(0x08);
    kv.push_back(0x08);

    std::vector<uint8_t> proto_hdr;
    proto_hdr.push_back(0x18);
    AppendVarint(proto_hdr, app_id_);

    std::vector<uint8_t> packet;
    packet.reserve(proto_hdr.size() + kv.size() + 24);
    AppendLe32(packet, kEMsgClientRichPresenceUpload | kProtoMask);
    AppendLe32(packet, static_cast<uint32_t>(proto_hdr.size()));
    AppendBytes(packet, proto_hdr.data(), proto_hdr.size());
    packet.push_back(0x0A);
    AppendVarint(packet, kv.size());
    AppendBytes(packet, kv.data(), kv.size());

    if (!impl_->fn_send_message(impl_->shared_conn,
                                impl_->hconn,
                                packet.data(),
                                static_cast<uint32_t>(packet.size()))) {
        SetError("Steam SendMessage(RichPresenceUpload) returned false");
        return false;
    }
    return true;
}

} // namespace mhwilds_presence
