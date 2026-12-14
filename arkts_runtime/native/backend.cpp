#include "state.h"
#include <napi/native_api.h>
#include <atomic>
#include <mutex>
#include <thread>
#include <vector>
#include <memory>
#include <new>
#include <unordered_set>
#include <string>
#include <cstring>

namespace {
void retain(State *s) { s->owners.fetch_add(1); }
void release(State *s) { if (s->owners.fetch_sub(1) == 1) delete s; }
void finalized(napi_env, void *data, void *) { release(static_cast<State *>(data)); }
bool isOwner(State *s) { return stateIsOwner(s); }
int32_t post(State *s, int64_t id) { return statePost(s, id); }

void dispatch(napi_env env, napi_value, void *context, void *data) {
    auto *s = static_cast<State *>(context);
    std::unique_ptr<int64_t> id(static_cast<int64_t *>(data));
    int64_t task = id ? *id : kTaskWake;
    if (task == kTaskTurnEnd) { s->budget.turnEnded(); return; }
    if (!env || !s->alive.load()) {
        if (isUserTask(task)) s->callback(task, 1);
        return;
    }
    s->pins.drainUnlessInFlight(s);
    if (isUserTask(task)) s->callback(task, 0);
}

void cleanup(void *data) {
    auto *s = static_cast<State *>(data);
    s->tasks.abortAfter([s] {
        s->alive.store(false);
        s->pins.cleanup(s);
    });
}
}

AtsRtExtPin *Pins::create(State *s, napi_value value, napi_status *status) {
    auto *pin = new (std::nothrow) AtsRtExtPin(s);
    if (!pin) { *status = napi_generic_failure; return nullptr; }
    *status = napi_create_strong_reference(s->env, value, &pin->strong);
    if (*status == napi_ok && read == PinRead::Alias) *status = napi_get_strong_reference_value(s->env, pin->strong, &pin->alias);
    if (*status != napi_ok) {
        if (pin->strong) napi_delete_strong_reference(s->env, pin->strong);
        delete pin;
        return nullptr;
    }
    retain(s);
    return pin;
}

napi_status Pins::value(State *s, const AtsRtExtPin *pin, napi_value *result) const {
    switch (read) {
        case PinRead::Alias: *result = pin->alias; return napi_ok;
        case PinRead::Fetch: return napi_get_strong_reference_value(s->env, pin->strong, result);
    }
    return napi_generic_failure;
}

PushResult Pins::push(AtsRtExtPin *pin) {
    AtsRtExtPin *head = deaths.load(std::memory_order_acquire);
    do {
        if (head == tombstone()) {
            State *s = pin->state;
            delete pin;
            release(s);
            return PushResult::Freed;
        }
        pin->nextDead = head;
    } while (!deaths.compare_exchange_weak(head, pin, std::memory_order_acq_rel, std::memory_order_acquire));
    return head == nullptr && !wakeQueued.exchange(true) ? PushResult::QueuedWakeNeeded : PushResult::Queued;
}

void Pins::drainUnlessInFlight(State *s, const AtsRtExtPin *const *keepForOp, size_t keepCount) {
    if (s->inFlightCount != 0) return;
    wakeQueued.store(false);
    AtsRtExtPin *head = deaths.exchange(nullptr, std::memory_order_acq_rel);
    if (head == tombstone()) { deaths.store(tombstone()); return; }
    while (head) {
        AtsRtExtPin *next = head->nextDead;
        bool kept = false;
        for (size_t i = 0; i < keepCount; ++i) kept = kept || keepForOp[i] == head;
        if (kept) {
            if (push(head) == PushResult::QueuedWakeNeeded) post(s, kTaskWake);
        } else {
            napi_delete_strong_reference(s->env, head->strong);
            delete head;
            release(s);
        }
        head = next;
    }
}

void Pins::cleanup(State *s) {
    AtsRtExtPin *head = deaths.exchange(tombstone(), std::memory_order_acq_rel);
    while (head && head != tombstone()) {
        AtsRtExtPin *next = head->nextDead;
        napi_delete_strong_reference(s->env, head->strong);
        delete head;
        release(s);
        head = next;
    }
}

void Pins::aliasCheck(State *s) {
    napi_handle_scope scope;
    if (napi_open_handle_scope(s->env, &scope) != napi_ok) return;
    napi_value object, a = nullptr, b = nullptr;
    napi_strong_ref ref = nullptr;
    if (napi_create_object(s->env, &object) == napi_ok &&
        napi_create_strong_reference(s->env, object, &ref) == napi_ok &&
        napi_get_strong_reference_value(s->env, ref, &a) == napi_ok &&
        napi_get_strong_reference_value(s->env, ref, &b) == napi_ok && a && a == b) {
        read = PinRead::Alias;
    }
    if (ref) napi_delete_strong_reference(s->env, ref);
    napi_close_handle_scope(s->env, scope);
}

extern "C" void *ats_rt_ext_bind(void *raw, ats_rt_ext_task_callback callback) try {
    if (!raw || !callback) return nullptr;
    auto s = std::make_unique<State>();
    s->env = static_cast<napi_env>(raw); s->owner = pthread_self(); s->callback = callback;
    napi_value name;
    if (napi_create_string_utf8(s->env, "ArkTSRuntime", NAPI_AUTO_LENGTH, &name) != napi_ok) return nullptr;
    if (s->tasks.create(s->env, name, s.get(), finalized, dispatch) != napi_ok) return nullptr;
    retain(s.get());
    if (napi_add_env_cleanup_hook(s->env, cleanup, s.get()) != napi_ok) {
        auto *failed = s.release();
        failed->tasks.abort();
        release(failed); return nullptr;
    }
    if (s->tasks.unref(s->env) != napi_ok) {
        napi_remove_env_cleanup_hook(s->env, cleanup, s.get());
        auto *failed = s.release();
        failed->tasks.abort();
        release(failed); return nullptr;
    }
    s->pins.aliasCheck(s.get());
    return s.release();
} catch (...) { return nullptr; }
extern "C" int32_t ats_rt_ext_is_owner(void *raw) {
    auto *s = static_cast<State *>(raw); return s && isOwner(s);
}
extern "C" int32_t ats_rt_ext_alive(void *raw) {
    auto *s = static_cast<State *>(raw); return s && s->alive.load();
}
extern "C" int32_t ats_rt_ext_access_status(void *raw) {
    if (!ats_rt_ext_alive(raw)) return ATS_RT_EXT_ACCESS_DEAD;
    return ats_rt_ext_is_owner(raw) ? ATS_RT_EXT_ACCESS_OK : ATS_RT_EXT_ACCESS_WRONG_THREAD;
}
extern "C" int32_t ats_rt_ext_post(void *raw, int64_t id) {
    auto *s = static_cast<State *>(raw);
    if (!s) return napi_closing;
    if (!isUserTask(id)) return napi_invalid_arg;
    return post(s, id);
}
extern "C" int32_t ats_rt_ext_open_scope(void *raw, void **scope, int32_t flags) {
    auto *s = static_cast<State *>(raw);
    if (ats_rt_ext_access_status(raw) != ATS_RT_EXT_ACCESS_OK) return napi_generic_failure;
    bool inFlight = flags & ATS_RT_EXT_SCOPE_IN_FLIGHT;
    if ((flags & ATS_RT_EXT_SCOPE_DRAIN_CHECK) && s->inFlightCount == 0 && s->pins.hasDeaths()) return ATS_RT_EXT_DRAIN_FIRST;
    if (!s->openFrames.makeRoom()) return napi_generic_failure;
    auto status = napi_open_handle_scope(s->env, reinterpret_cast<napi_handle_scope *>(scope));
    if (status == napi_ok) {
        if (inFlight) ++s->inFlightCount;
        s->openFrames.push({s->budget.enter(), inFlight});
    }
    return status;
}
extern "C" void ats_rt_ext_drain(void *raw) {
    auto *s = static_cast<State *>(raw);
    if (ats_rt_ext_access_status(raw) == ATS_RT_EXT_ACCESS_OK) s->pins.drainUnlessInFlight(s);
}
extern "C" int32_t ats_rt_ext_close_scope(void *raw, void *scope) {
    auto *s = static_cast<State *>(raw);
    if (ats_rt_ext_access_status(raw) != ATS_RT_EXT_ACCESS_OK) return napi_generic_failure;
    OpenFrame frame = s->openFrames.pop();
    if (frame.inFlight) --s->inFlightCount;
    s->budget.exit(frame.savedUnits);
    return napi_close_handle_scope(s->env, static_cast<napi_handle_scope>(scope));
}
extern "C" int32_t ats_rt_ext_pin(void *raw, void *value, void **pin) {
    auto *s = static_cast<State *>(raw);
    if (ats_rt_ext_access_status(raw) != ATS_RT_EXT_ACCESS_OK) return napi_generic_failure;
    napi_status status;
    *pin = s->pins.create(s, static_cast<napi_value>(value), &status);
    return status;
}
extern "C" int32_t ats_rt_ext_pin_value(void *raw, void *pin, void **value) {
    auto *s = static_cast<State *>(raw);
    if (!pin || ats_rt_ext_access_status(raw) != ATS_RT_EXT_ACCESS_OK) return napi_generic_failure;
    return s->pins.value(s, static_cast<AtsRtExtPin *>(pin), reinterpret_cast<napi_value *>(value));
}
extern "C" void ats_rt_ext_unpin(void *raw) {
    auto *pin = static_cast<AtsRtExtPin *>(raw);
    if (!pin) return;
    State *s = pin->state;
    if (s->pins.push(pin) == PushResult::QueuedWakeNeeded) post(s, kTaskWake);
}
extern "C" int32_t ats_rt_ext_pin_read_mode(void *raw) {
    return static_cast<State *>(raw)->pins.read == PinRead::Alias ? ATS_RT_EXT_PIN_READ_ALIAS : ATS_RT_EXT_PIN_READ_FETCH;
}

extern "C" void ats_rt_ext_release_state(void *raw) { if (raw) release(static_cast<State *>(raw)); }

namespace {
using FunctionCallback = void *(*)(int64_t, size_t, void **);
using FunctionFinalizer = void (*)(int64_t);
struct FunctionData { State *state; int64_t id; FunctionCallback call; FunctionFinalizer drop; };
napi_value invoke(napi_env env, napi_callback_info info) try {
    napi_value stack[8];
    size_t count = 8; void *data = nullptr;
    if (napi_get_cb_info(env, info, &count, stack, nullptr, &data) != napi_ok) return nullptr;
    auto *f = static_cast<FunctionData *>(data);
    ats_rt_ext::HostBudget::Frame frame(f->state->budget);
    if (count <= 8) return static_cast<napi_value>(f->call(f->id, count, reinterpret_cast<void **>(stack)));
    std::vector<napi_value> args(count);
    if (napi_get_cb_info(env, info, &count, args.data(), nullptr, nullptr) != napi_ok) return nullptr;
    return static_cast<napi_value>(f->call(f->id, count, reinterpret_cast<void **>(args.data())));
} catch (...) { napi_throw_error(env, nullptr, "Native callback allocation failed"); return nullptr; }
void dropFunction(napi_env, void *data, void *) {
    std::unique_ptr<FunctionData> f(static_cast<FunctionData *>(data));
    f->drop(f->id);
}
}
extern "C" int32_t ats_rt_ext_create_function(void *raw, int64_t id, FunctionCallback call,
    FunctionFinalizer drop, void **result) try {
    auto *s = static_cast<State *>(raw);
    if (!ats_rt_ext_alive(raw) || !ats_rt_ext_is_owner(raw)) return napi_generic_failure;
    auto f = std::make_unique<FunctionData>(FunctionData{s, id, call, drop});
    napi_value function;
    auto status = napi_create_function(s->env, nullptr, 0, invoke, f.get(), &function);
    if (status != napi_ok) return status;
    status = napi_add_finalizer(s->env, function, f.get(), dropFunction, nullptr, nullptr);
    if (status != napi_ok) return status;
    f.release(); *result = function; return napi_ok;
} catch (...) { return napi_generic_failure; }
namespace {
struct ExternalData { int64_t id; FunctionFinalizer drop; };
std::mutex externalMutex;
std::unordered_set<ExternalData *> externalData;
void dropExternal(napi_env, void *data, void *) {
    std::unique_ptr<ExternalData> external(static_cast<ExternalData *>(data));
    { std::lock_guard<std::mutex> lock(externalMutex); externalData.erase(external.get()); }
    external->drop(external->id);
}
}
extern "C" int32_t ats_rt_ext_create_external(void *raw, int64_t id, FunctionFinalizer drop, void **result) try {
    auto *s = static_cast<State *>(raw);
    if (!ats_rt_ext_alive(raw) || !ats_rt_ext_is_owner(raw)) return napi_generic_failure;
    auto data = std::make_unique<ExternalData>(ExternalData{id, drop});
    auto status = napi_create_external(s->env, data.get(), dropExternal, nullptr, reinterpret_cast<napi_value *>(result));
    if (status == napi_ok) {
        std::lock_guard<std::mutex> lock(externalMutex);
        externalData.insert(data.release());
    }
    return status;
} catch (...) { return napi_generic_failure; }
extern "C" int32_t ats_rt_ext_external_id(void *raw, void *value, int64_t *id) {
    auto *s = static_cast<State *>(raw);
    if (!ats_rt_ext_alive(raw) || !ats_rt_ext_is_owner(raw)) return napi_generic_failure;
    void *data = nullptr;
    auto status = napi_get_value_external(s->env, static_cast<napi_value>(value), &data);
    if (status == napi_ok) {
        std::lock_guard<std::mutex> lock(externalMutex);
        auto *external = static_cast<ExternalData *>(data);
        if (!externalData.count(external)) return napi_invalid_arg;
        *id = external->id;
    }
    return status;
}
extern "C" int32_t ats_rt_ext_bigint_create(void *raw, int32_t negative, const uint8_t *bytes,
    size_t length, void **result) try {
    auto *s = static_cast<State *>(raw);
    if (!ats_rt_ext_alive(raw) || !ats_rt_ext_is_owner(raw)) return napi_generic_failure;
    std::vector<uint64_t> words((length + 7) / 8, 0);
    for (size_t i = 0; i < length; ++i) words[i / 8] |= uint64_t(bytes[length - 1 - i]) << ((i % 8) * 8);
    if (words.empty()) words.push_back(0);
    return napi_create_bigint_words(s->env, negative, words.size(), words.data(), reinterpret_cast<napi_value *>(result));
} catch (...) { return napi_generic_failure; }
extern "C" int32_t ats_rt_ext_bigint_size(void *raw, void *value, size_t *length) {
    auto *s = static_cast<State *>(raw);
    if (!ats_rt_ext_alive(raw) || !ats_rt_ext_is_owner(raw)) return napi_generic_failure;
    size_t words = 0;
    auto status = napi_get_value_bigint_words(s->env, static_cast<napi_value>(value), nullptr, &words, nullptr);
    if (status == napi_ok) *length = words * 8;
    return status;
}
extern "C" int32_t ats_rt_ext_bigint_read(void *raw, void *value, int32_t *negative,
    uint8_t *bytes, size_t length) try {
    auto *s = static_cast<State *>(raw);
    if (!ats_rt_ext_alive(raw) || !ats_rt_ext_is_owner(raw)) return napi_generic_failure;
    size_t count = length / 8;
    std::vector<uint64_t> words(count);
    auto status = napi_get_value_bigint_words(s->env, static_cast<napi_value>(value), negative, &count, words.data());
    if (status != napi_ok || count * 8 > length) return status == napi_ok ? napi_invalid_arg : status;
    for (size_t i = 0; i < length; ++i) bytes[length - 1 - i] = uint8_t(words[i / 8] >> ((i % 8) * 8));
    return napi_ok;
} catch (...) { return napi_generic_failure; }

extern "C" int32_t ats_rt_ext_create_array(void *raw, size_t count, const int32_t *kinds,
    void *const *values, const double *numbers, void **result) {
    auto env = static_cast<napi_env>(raw);
    if (!env || !result || count > UINT32_MAX || (count && (!kinds || !values || !numbers))) return napi_invalid_arg;
    napi_value array;
    auto status = napi_create_array_with_length(env, count, &array);
    if (status != napi_ok) return status;
    for (size_t i = 0; i < count; ++i) {
        napi_value value = static_cast<napi_value>(values[i]);
        switch (kinds[i]) {
            case napi_undefined: status = napi_get_undefined(env, &value); break;
            case napi_null: status = napi_get_null(env, &value); break;
            case napi_boolean: status = napi_get_boolean(env, numbers[i] != 0, &value); break;
            case napi_number: status = napi_create_double(env, numbers[i], &value); break;
            default: break;
        }
        if (status != napi_ok) return status;
        status = napi_set_element(env, array, static_cast<uint32_t>(i), value);
        if (status != napi_ok) return status;
        bool pending = false;
        status = napi_is_exception_pending(env, &pending);
        if (status != napi_ok || pending) return pending ? napi_pending_exception : status;
    }
    *result = array;
    return napi_ok;
}

extern "C" int32_t ats_rt_ext_get_array_element(void *raw, void *value, int64_t index, uint32_t *length, void **result) {
    auto env = static_cast<napi_env>(raw);
    auto array = static_cast<napi_value>(value);
    bool isArray = false;
    auto status = napi_is_array(env, array, &isArray);
    if (status != napi_ok) return status;
    if (!isArray) return napi_array_expected;
    status = napi_get_array_length(env, array, length);
    if (status != napi_ok) return status;
    if (index < 0 || static_cast<uint64_t>(index) >= *length) return ATS_RT_EXT_INDEX_OUT_OF_RANGE;
    return napi_get_element(env, array, static_cast<uint32_t>(index), reinterpret_cast<napi_value *>(result));
}

extern "C" int32_t ats_rt_ext_create_number_array(void *raw, const double *numbers, size_t count, void **result) {
    auto env = static_cast<napi_env>(raw);
    if (!env || !result || count > UINT32_MAX || (count && !numbers)) return napi_invalid_arg;
    napi_value array;
    auto status = napi_create_array_with_length(env, count, &array);
    if (status != napi_ok) return status;
    for (size_t i = 0; i < count; ++i) {
        napi_value value;
        status = napi_create_double(env, numbers[i], &value);
        if (status != napi_ok) return status;
        status = napi_set_element(env, array, static_cast<uint32_t>(i), value);
        if (status != napi_ok) return status;
        bool pending = false;
        status = napi_is_exception_pending(env, &pending);
        if (status != napi_ok || pending) return pending ? napi_pending_exception : status;
    }
    *result = array;
    return napi_ok;
}
extern "C" int32_t ats_rt_ext_read_number_array(void *raw, void *value, double *numbers, size_t count,
    uint32_t *index, uint32_t *length, void **bad_value) {
    auto env = static_cast<napi_env>(raw);
    auto array = static_cast<napi_value>(value);
    if (!env || !index || !length || !bad_value || count > UINT32_MAX || (count && !numbers)) return napi_invalid_arg;
    for (size_t i = 0; i < count; ++i) {
        *index = static_cast<uint32_t>(i);
        auto status = napi_get_array_length(env, array, length);
        if (status != napi_ok) return status;
        if (i >= *length) return ATS_RT_EXT_INDEX_OUT_OF_RANGE;
        napi_value element;
        status = napi_get_element(env, array, *index, &element);
        if (status != napi_ok) return status;
        bool pending = false;
        status = napi_is_exception_pending(env, &pending);
        if (status != napi_ok || pending) return pending ? napi_pending_exception : status;
        status = napi_get_value_double(env, element, &numbers[i]);
        if (status != napi_ok) { *bad_value = element; return status; }
    }
    return napi_ok;
}

extern "C" int32_t ats_rt_ext_short_string_capacity(void *raw, void *value, size_t *capacity) {
    auto env = static_cast<napi_env>(raw);
    size_t units;
    auto status = napi_get_value_string_utf16(env, static_cast<napi_value>(value), nullptr, 0, &units);
    if (status == napi_ok) *capacity = units <= 128 ? units * 3 + 1 : 0;
    return status;
}

extern "C" int32_t ats_rt_ext_copy_short_string(void *raw, void *value, uint8_t *bytes, size_t capacity, size_t *size) {
    auto env = static_cast<napi_env>(raw);
    size_t units;
    auto status = napi_get_value_string_utf16(env, static_cast<napi_value>(value), nullptr, 0, &units);
    if (status != napi_ok) return status;
    if (units > 128 || capacity < units * 3 + 1) return napi_invalid_arg;
    return napi_get_value_string_utf8(env, static_cast<napi_value>(value), reinterpret_cast<char *>(bytes), capacity, size);
}

extern "C" int32_t ats_rt_ext_get_property_utf8(void *raw, void *object, const uint8_t *bytes, size_t length, void **result) try {
    auto env = static_cast<napi_env>(raw);
    auto target = static_cast<napi_value>(object);
    if (length && std::memchr(bytes, 0, length)) {
        napi_value key;
        auto status = napi_create_string_utf8(env, reinterpret_cast<const char *>(bytes), length, &key);
        if (status != napi_ok) return status;
        return napi_get_property(env, target, key, reinterpret_cast<napi_value *>(result));
    }
    std::string key;
    if (length) key.assign(reinterpret_cast<const char *>(bytes), length);
    return napi_get_named_property(env, target, key.c_str(), reinterpret_cast<napi_value *>(result));
} catch (...) { return napi_generic_failure; }
extern "C" int32_t ats_rt_ext_set_property_utf8(void *raw, void *object, const uint8_t *bytes, size_t length, void *value) try {
    auto env = static_cast<napi_env>(raw);
    auto target = static_cast<napi_value>(object);
    auto element = static_cast<napi_value>(value);
    if (length && std::memchr(bytes, 0, length)) {
        napi_value key;
        auto status = napi_create_string_utf8(env, reinterpret_cast<const char *>(bytes), length, &key);
        if (status != napi_ok) return status;
        return napi_set_property(env, target, key, element);
    }
    std::string key;
    if (length) key.assign(reinterpret_cast<const char *>(bytes), length);
    return napi_set_named_property(env, target, key.c_str(), element);
} catch (...) { return napi_generic_failure; }
extern "C" int32_t ats_rt_ext_get_number_property(void *raw, void *object, double index, void **result) {
    auto env = static_cast<napi_env>(raw);
    napi_value key;
    auto status = napi_create_double(env, index, &key);
    if (status != napi_ok) return status;
    return napi_get_property(env, static_cast<napi_value>(object), key, reinterpret_cast<napi_value *>(result));
}

extern "C" ats_rt_ext_value_info ats_rt_ext_decode_value(void *raw, void *value) {
    auto env = static_cast<napi_env>(raw);
    auto local = static_cast<napi_value>(value);
    ats_rt_ext_value_info result{0.0, -1, napi_ok};
    if (napi_get_value_double(env, local, &result.scalar) == napi_ok) {
        result.kind = napi_number;
        return result;
    }
    napi_valuetype kind;
    result.status = napi_typeof(env, local, &kind);
    if (result.status != napi_ok) return result;
    result.kind = kind;
    if (kind == napi_number) result.status = napi_get_value_double(env, local, &result.scalar);
    else if (kind == napi_boolean) {
        bool boolean;
        result.status = napi_get_value_bool(env, local, &boolean);
        if (result.status == napi_ok) result.scalar = boolean ? 1.0 : 0.0;
    }
    return result;
}

extern "C" int32_t ats_rt_ext_element_read(void *raw, void *value, int64_t index, uint32_t *length, void **result,
                                    ats_rt_ext_value_info *info) {
    auto env = static_cast<napi_env>(raw);
    auto array = static_cast<napi_value>(value);
    auto status = napi_get_array_length(env, array, length);
    if (status != napi_ok) return status;
    if (index < 0 || static_cast<uint64_t>(index) >= *length) return ATS_RT_EXT_INDEX_OUT_OF_RANGE;
    status = napi_get_element(env, array, static_cast<uint32_t>(index), reinterpret_cast<napi_value *>(result));
    if (status != napi_ok) return status;
    bool pending = false;
    napi_is_exception_pending(env, &pending);
    if (pending) return napi_pending_exception;
    auto element = static_cast<napi_value>(*result);
    info->status = napi_ok;
    if (napi_get_value_double(env, element, &info->scalar) == napi_ok) {
        info->kind = napi_number;
        return napi_ok;
    }
    napi_valuetype kind;
    status = napi_typeof(env, element, &kind);
    if (status != napi_ok) return status;
    info->kind = kind;
    info->scalar = 0.0;
    if (kind == napi_boolean) {
        bool boolean = false;
        status = napi_get_value_bool(env, element, &boolean);
        info->scalar = boolean ? 1.0 : 0.0;
        return status;
    }
    return napi_ok;
}

extern "C" int32_t ats_rt_ext_element_write_f64(void *raw, void *value, uint32_t index, double number) {
    auto env = static_cast<napi_env>(raw);
    napi_value element;
    auto status = napi_create_double(env, number, &element);
    if (status != napi_ok) return status;
    status = napi_set_element(env, static_cast<napi_value>(value), index, element);
    if (status != napi_ok) return status;
    bool pending = false;
    napi_is_exception_pending(env, &pending);
    if (pending) return napi_pending_exception;
    return napi_ok;
}

extern "C" int32_t ats_rt_ext_element_write(void *raw, void *value, uint32_t index, void *element) {
    auto env = static_cast<napi_env>(raw);
    auto status = napi_set_element(env, static_cast<napi_value>(value), index, static_cast<napi_value>(element));
    if (status != napi_ok) return status;
    bool pending = false;
    napi_is_exception_pending(env, &pending);
    if (pending) return napi_pending_exception;
    return napi_ok;
}

namespace {
struct ExceptionUtf8 {
    const char *data = nullptr;
    size_t length = 0;
    std::string heap;
};

template <size_t StackSize>
bool readExceptionUtf8(napi_env env, napi_value value, char (&stackBuf)[StackSize], ExceptionUtf8 &out) {
    size_t len = 0;
    if (napi_get_value_string_utf8(env, value, stackBuf, StackSize, &len) != napi_ok) return false;
    if (len + 4 < StackSize) {
        out.data = stackBuf;
        out.length = len;
        return true;
    }
    size_t fullLen = 0;
    if (napi_get_value_string_utf8(env, value, nullptr, 0, &fullLen) != napi_ok) return false;
    out.heap.resize(fullLen + 1);
    size_t copied = 0;
    if (napi_get_value_string_utf8(env, value, out.heap.data(), fullLen + 1, &copied) != napi_ok) return false;
    out.data = out.heap.data();
    out.length = copied;
    return true;
}

void appendBytes(std::vector<uint8_t> &dst, const char *src, size_t len) {
    if (len) {
        const auto *bytes = reinterpret_cast<const uint8_t *>(src);
        dst.insert(dst.end(), bytes, bytes + len);
    }
}
}

extern "C" int32_t ats_rt_ext_take_exception(void *raw, size_t *outLength) try {
    if (outLength) *outLength = 0;
    auto *s = static_cast<State *>(raw);
    if (!s || !s->alive.load(std::memory_order_relaxed) || !stateIsOwner(s)) return 0;
    napi_env env = s->env;
    bool pending = false;
    if (napi_is_exception_pending(env, &pending) != napi_ok || !pending) return 0;
    napi_handle_scope scope = nullptr;
    if (napi_open_handle_scope(env, &scope) != napi_ok) return -1;
    struct ScopeGuard {
        State *s;
        napi_handle_scope scope;
        uint32_t savedUnits;
        ScopeGuard(State *s, napi_handle_scope scope)
            : s(s), scope(scope), savedUnits(s->budget.enter()) {
            ++s->inFlightCount;
        }
        ~ScopeGuard() {
            --s->inFlightCount;
            s->budget.exit(savedUnits);
            napi_close_handle_scope(s->env, scope);
        }
    } guard(s, scope);
    napi_value error = nullptr;
    if (napi_get_and_clear_last_exception(env, &error) != napi_ok || !error) return -1;
    napi_valuetype kind = napi_undefined;
    const bool haveKind = napi_typeof(env, error, &kind) == napi_ok;
    napi_value message = nullptr;
    auto coerced = napi_coerce_to_string(env, error, &message);
    bool coercePending = false;
    napi_is_exception_pending(env, &coercePending);
    if (coerced != napi_ok || coercePending || !message) {
        napi_value discarded = nullptr;
        napi_get_and_clear_last_exception(env, &discarded);
        return -1;
    }
    char msgStack[512];
    ExceptionUtf8 msg;
    if (!readExceptionUtf8(env, message, msgStack, msg)) {
        napi_value discarded = nullptr;
        napi_get_and_clear_last_exception(env, &discarded);
        return -1;
    }
    char stackBuf[1024];
    ExceptionUtf8 stackText;
    bool hasStack = false;
    if (haveKind && (kind == napi_object || kind == napi_function)) {
        napi_value stackVal = nullptr;
        auto stackStatus = napi_get_named_property(env, error, "stack", &stackVal);
        bool stackPending = false;
        napi_is_exception_pending(env, &stackPending);
        if (stackStatus != napi_ok || stackPending) {
            napi_value discarded = nullptr;
            napi_get_and_clear_last_exception(env, &discarded);
        } else if (stackVal) {
            napi_valuetype stackKind = napi_undefined;
            if (napi_typeof(env, stackVal, &stackKind) == napi_ok && stackKind == napi_string) {
                if (readExceptionUtf8(env, stackVal, stackBuf, stackText)) {
                    hasStack = true;
                } else {
                    napi_value discarded = nullptr;
                    napi_get_and_clear_last_exception(env, &discarded);
                }
            }
        }
    }
    auto &out = s->text;
    out.clear();
    if (haveKind && kind == napi_string) {
        static constexpr char kPrefix[] = "message: ";
        out.reserve(sizeof(kPrefix) - 1 + msg.length);
        appendBytes(out, kPrefix, sizeof(kPrefix) - 1);
        appendBytes(out, msg.data, msg.length);
    } else {
        out.reserve(msg.length + (hasStack ? 1 + stackText.length : 0));
        for (size_t i = 0; i < msg.length; ++i) {
            if (msg.data[i] == ':' && i + 1 < msg.length && msg.data[i + 1] == ' ') {
                out.push_back(static_cast<uint8_t>('\n'));
                ++i;
            } else {
                out.push_back(static_cast<uint8_t>(msg.data[i]));
            }
        }
        if (hasStack) {
            out.push_back(static_cast<uint8_t>('\n'));
            appendBytes(out, stackText.data, stackText.length);
        }
    }
    if (outLength) *outLength = out.size();
    return 1;
} catch (...) { return -1; }

extern "C" void ats_rt_ext_text_take(void *raw, uint8_t *dst, size_t length) {
    auto *s = static_cast<State *>(raw);
    if (length) std::memcpy(dst, s->text.data(), length);
}
