#pragma once

#include <algorithm>
#include <cstdint>
#include <map>
#include <string>
#include <vector>

namespace sg_parent_context_cleanup {

using Metadata = std::map<std::string, std::string>;

struct Baseline {
    std::string key;
    bool present = false;
    std::string value;
    std::string ownedValue;
};

struct Request {
    std::string sessionID;
    std::string contextURI;
    std::string currentURI;
    std::string currentUID;
    std::string owner;
    uint64_t controlRevision = 0;
    Metadata expectedParentMetadata;
    std::vector<Baseline> baselines;
};

struct Plan {
    Metadata targetMetadata;
    std::vector<std::string> eraseKeys;
    std::vector<std::string> preservedChangedKeys;
};

inline bool validText(const std::string &value, size_t cap, bool allowEmpty = false) {
    return value.size() <= cap && (allowEmpty || !value.empty()) &&
        value.find('\0') == std::string::npos;
}

inline bool validRequestShape(const Request &request) {
    if (!validText(request.sessionID, 1024) || !validText(request.contextURI, 1024) ||
        !validText(request.currentURI, 1024) || !validText(request.currentUID, 1024) ||
        !validText(request.owner, 1024) || !request.controlRevision ||
        request.expectedParentMetadata.size() > 4096 || request.baselines.size() != 5)
        return false;
    static const char *required[] = {
        "automix.mode", "vitrine.autodj.initial-mode-owner", "automix.mode_on_tracks",
        "automix.queue", "automix.autoplay"
    };
    for (const char *key : required) {
        const auto it = std::find_if(request.baselines.begin(), request.baselines.end(),
            [&](const Baseline &baseline) { return baseline.key == key; });
        if (it == request.baselines.end()) return false;
        if (!validText(it->key, 128) || !validText(it->ownedValue, 1024)) return false;
        if (it->present) {
            if (!validText(it->value, 65536, true)) return false;
        } else if (!it->value.empty()) return false;
    }
    for (size_t i = 0; i < request.baselines.size(); ++i)
        for (size_t j = i + 1; j < request.baselines.size(); ++j)
            if (request.baselines[i].key == request.baselines[j].key) return false;
    const auto mode = request.expectedParentMetadata.find("automix.mode");
    const auto owner = request.expectedParentMetadata.find("vitrine.autodj.initial-mode-owner");
    if (mode == request.expectedParentMetadata.end() || mode->second != "auto" ||
        owner == request.expectedParentMetadata.end() || owner->second != request.owner)
        return false;
    const auto baselineFor = [&](const char *key) -> const Baseline * {
        for (const auto &baseline : request.baselines) if (baseline.key == key) return &baseline;
        return nullptr;
    };
    const Baseline *modeBaseline = baselineFor("automix.mode");
    const Baseline *ownerBaseline = baselineFor("vitrine.autodj.initial-mode-owner");
    if (!modeBaseline || modeBaseline->present || modeBaseline->ownedValue != "auto" ||
        !ownerBaseline || ownerBaseline->present || ownerBaseline->ownedValue != request.owner)
        return false;
    const Baseline *tracks = baselineFor("automix.mode_on_tracks");
    if (!tracks || (tracks->present && tracks->value != "true") || tracks->ownedValue != "true")
        return false;
    for (const char *key : {"automix.queue", "automix.autoplay"}) {
        const Baseline *flag = baselineFor(key);
        if (!flag || flag->ownedValue != "true") return false;
    }
    size_t bytes = 0;
    for (const auto &entry : request.expectedParentMetadata) {
        if (!validText(entry.first, 1024) || !validText(entry.second, 65536, true) ||
            entry.first.size() + entry.second.size() > 2 * 1024 * 1024 - bytes) return false;
        bytes += entry.first.size() + entry.second.size();
    }
    return true;
}

// The player projection may add presentation data. Check every value that
// cleanup can touch, then use the complete held map as the clone baseline.
inline bool ownedFieldsMatch(const Request &request, const Metadata &heldMetadata) {
    if (!validRequestShape(request)) return false;
    for (const auto &baseline : request.baselines) {
        const auto expected = request.expectedParentMetadata.find(baseline.key);
        const auto held = heldMetadata.find(baseline.key);
        if (expected == request.expectedParentMetadata.end()) {
            if (held != heldMetadata.end()) return false;
        } else if (held == heldMetadata.end() || held->second != expected->second) {
            return false;
        }
    }
    return true;
}

enum class PlanFailure {
    None,
    MalformedRequest,
    HeldMapMismatch,
    OwnedModeChanged,
    OwnedMarkerChanged,
};

inline PlanFailure buildPlan(const Request &request, const Metadata &heldMetadata, Plan &out) {
    out = Plan{};
    if (!validRequestShape(request)) return PlanFailure::MalformedRequest;
    if (heldMetadata != request.expectedParentMetadata) return PlanFailure::HeldMapMismatch;
    const auto mode = heldMetadata.find("automix.mode");
    if (mode == heldMetadata.end() || mode->second != "auto") return PlanFailure::OwnedModeChanged;
    const auto owner = heldMetadata.find("vitrine.autodj.initial-mode-owner");
    if (owner == heldMetadata.end() || owner->second != request.owner) return PlanFailure::OwnedMarkerChanged;

    out.targetMetadata = heldMetadata;
    for (const auto &baseline : request.baselines) {
        const auto current = heldMetadata.find(baseline.key);
        if (baseline.key == "automix.mode" || baseline.key == "vitrine.autodj.initial-mode-owner") {
            out.targetMetadata.erase(baseline.key);
            out.eraseKeys.push_back(baseline.key);
            continue;
        }
        if (baseline.present) {
            // A present baseline is never ours to erase. Any live value, including
            // an external change, stays exactly as observed in the held map.
            continue;
        }
        if (current == heldMetadata.end()) continue;
        if (current->second == baseline.ownedValue) {
            out.targetMetadata.erase(current->first);
            out.eraseKeys.push_back(current->first);
        } else {
            out.preservedChangedKeys.push_back(current->first);
        }
    }
    return PlanFailure::None;
}

inline bool bindingMatches(const Request &request, const std::string &sessionID,
    const std::string &contextURI, const std::string &currentURI, const std::string &currentUID,
    uint64_t liveControlRevision, bool controlOff) {
    return validRequestShape(request) && controlOff && liveControlRevision != 0 &&
        liveControlRevision == request.controlRevision && sessionID == request.sessionID &&
        contextURI == request.contextURI && currentURI == request.currentURI && currentUID == request.currentUID;
}

} // namespace sg_parent_context_cleanup
