#ifndef REFRAMEWORK_API_H
#define REFRAMEWORK_API_H

#ifndef __cplusplus
#include <stdbool.h>
#include <wchar.h>
#endif

/*
 * Minimal REFramework Plugin C API header (compatible with REFramework 1.x).
 * Upstream reference: https://github.com/praydog/REFramework/blob/master/include/reframework/API.h
 */

#define REFRAMEWORK_PLUGIN_VERSION_MAJOR 1
#define REFRAMEWORK_PLUGIN_VERSION_MINOR 4
#define REFRAMEWORK_PLUGIN_VERSION_PATCH 0

struct lua_State;

typedef void (*REFInitializedCb)();
typedef void (*REFLuaStateCreatedCb)(struct lua_State*);
typedef void (*REFLuaStateDestroyedCb)(struct lua_State*);
typedef void (*REFOnPresentCb)();
typedef void (*REFOnPreApplicationEntryCb)();
typedef void (*REFOnPostApplicationEntryCb)();
typedef void (*REFOnDeviceResetCb)();
typedef bool (*REFOnMessageCb)(void*, unsigned int, unsigned long long, long long);
typedef bool (*REFOnPreGuiDrawElementCb)(void*, void*);

typedef struct {
    void* context;
    void* malloc_fn;
    void* free_fn;
    void* user_data;
} REFImGuiFrameCbData;
typedef void (*REFOnImGuiFrameCb)(REFImGuiFrameCbData*);
typedef void (*REFOnImGuiDrawUICb)(REFImGuiFrameCbData*);

typedef struct lua_State* (*REFCreateScriptState)();
typedef void (*REFDeleteScriptState)(struct lua_State*);

typedef bool (*REFOnLuaStateCreatedFn)(REFLuaStateCreatedCb);
typedef bool (*REFOnLuaStateDestroyedFn)(REFLuaStateDestroyedCb);
typedef bool (*REFOnPresentFn)(REFOnPresentCb);
typedef bool (*REFOnPreApplicationEntryFn)(const char*, REFOnPreApplicationEntryCb);
typedef bool (*REFOnPostApplicationEntryFn)(const char*, REFOnPostApplicationEntryCb);
typedef void (*REFLuaLockUnlockFn)();
typedef bool (*REFOnDeviceResetFn)(REFOnDeviceResetCb);
typedef bool (*REFOnMessageFn)(REFOnMessageCb);

typedef bool (*REFOnImGuiFrameFn)(REFOnImGuiFrameCb);
typedef bool (*REFOnImGuiDrawUIFn)(REFOnImGuiDrawUICb);
typedef bool (*REFOnPreGuiDrawElementFn)(REFOnPreGuiDrawElementCb);

typedef struct {
    int major;
    int minor;
    int patch;
    const char* game_name;
} REFrameworkPluginVersion;

typedef struct {
    REFOnLuaStateCreatedFn on_lua_state_created;
    REFOnLuaStateDestroyedFn on_lua_state_destroyed;
    REFOnPresentFn on_present;
    REFOnPreApplicationEntryFn on_pre_application_entry;
    REFOnPostApplicationEntryFn on_post_application_entry;
    REFLuaLockUnlockFn lock_lua;
    REFLuaLockUnlockFn unlock_lua;
    REFOnDeviceResetFn on_device_reset;
    REFOnMessageFn on_message;
    void (*log_error)(const char* format, ...);
    void (*log_warn)(const char* format, ...);
    void (*log_info)(const char* format, ...);
    bool (*is_drawing_ui)();
    REFCreateScriptState create_script_state;
    REFDeleteScriptState delete_script_state;
    REFOnImGuiFrameFn on_imgui_frame;
    REFOnImGuiDrawUIFn on_imgui_draw_ui;
    REFOnPreGuiDrawElementFn on_pre_gui_draw_element;
} REFrameworkPluginFunctions;

typedef struct {
    int renderer_type;
    void* device;
    void* swapchain;
    void* command_queue;
} REFrameworkRendererData;

typedef struct {
    void* reframework_module;
    const REFrameworkPluginVersion* version;
    const REFrameworkPluginFunctions* functions;
    const REFrameworkRendererData* renderer_data;
    const void* sdk;
} REFrameworkPluginInitializeParam;

#endif /* REFRAMEWORK_API_H */
