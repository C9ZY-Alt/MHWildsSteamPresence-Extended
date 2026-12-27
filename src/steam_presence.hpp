#pragma once

#include <cstdint>
#include <functional>
#include <string>
#include <utility>
#include <vector>

namespace mhwilds_presence {

constexpr uint64_t kMHWildsAppId = 2246340ULL;
constexpr size_t kSteamExtraInfoMaxBytes = 63;

using LogCallback = std::function<void(const std::string&)>;

// Truncates a UTF-8 string cleanly to at most max_bytes without splitting a multi-byte codepoint.
std::string TruncateUtf8Bytes(const std::string& input, size_t max_bytes);

class SteamPresenceClient {
public:
    explicit SteamPresenceClient(uint64_t app_id = kMHWildsAppId);
    ~SteamPresenceClient();

    SteamPresenceClient(const SteamPresenceClient&) = delete;
    SteamPresenceClient& operator=(const SteamPresenceClient&) = delete;

    void SetLogger(LogCallback logger);

    // Discovers steamclient64.dll via registry, verifies RTTI vtable slots on disk,
    // connects to the running Steam client, and allocates a shared connection.
    bool Initialize();

    // Releases Steam shared connection, user handle, and IPC pipe.
    void Shutdown();

    bool IsReady() const { return ready_; }
    uint64_t SteamId() const { return steam_id_; }
    uint32_t AccountId() const { return account_id_; }
    uint64_t AppId() const { return app_id_; }
    const std::string& LastError() const { return last_error_; }

    // Drains pending callbacks on our Steam pipe.
    void PumpCallbacks();

    // Queries Steam's local client cache for the current user's displayed game AppID, title, and lobby ID.
    uint64_t GetLocalDisplayedAppId() const;
    uint64_t GetLocalLobbySteamId() const;
    std::string GetLocalDisplayedTitle() const;

    // Sends CMsgClientGamesPlayed (game_extra_info) for our AppID while preserving
    // the active Steam lobby_steam_id (game_data_blob), game_flags, owner_id, and client_os_type.
    // Returns false and leaves Steam untouched if another game is currently displayed.
    bool SetGameTitle(const std::string& title_utf8);

    // Sends CMsgClientRichPresenceUpload with binary KeyValues (pass empty vector to clear).
    bool UploadRichPresence(const std::vector<std::pair<std::string, std::string>>& kv_pairs);

private:
    struct Impl;
    void SetError(const std::string& msg);
    void Log(const std::string& msg) const;

    uint64_t app_id_ = kMHWildsAppId;
    uint64_t steam_id_ = 0;
    uint32_t account_id_ = 0;
    bool ready_ = false;
    std::string last_error_;
    LogCallback logger_;
    Impl* impl_ = nullptr;
};

} // namespace mhwilds_presence
