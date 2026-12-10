#pragma once
#include <cstddef>
#include <cstdint>
#include <string>

// App-owned receipt identity. The publication epoch belongs to the original
// occurrence; a later OFF cleanup has its own independently verified epoch.
namespace sg_current_refresh_receipt {
struct Identity {
    std::string token, sessionID, contextURI, playbackID, uri, uid;
    uint64_t controlRevision = 0;
};
inline bool text(const std::string &value, size_t cap) noexcept {
    return !value.empty() && value.size() <= cap && value.find('\0') == std::string::npos;
}
inline bool valid(const Identity &value) noexcept {
    if (value.token.size() != 36 || !value.controlRevision ||
        !text(value.sessionID, 1024) || !text(value.contextURI, 1024) ||
        !text(value.playbackID, 1024) || !text(value.uid, 1024) ||
        value.uri.size() != 36 || value.uri.compare(0, 14, "spotify:track:")) return false;
    for (size_t i = 0; i < value.token.size(); ++i) {
        const char c = value.token[i];
        if (i == 8 || i == 13 || i == 18 || i == 23) { if (c != '-') return false; }
        else if (!((c >= '0' && c <= '9') || (c >= 'A' && c <= 'F') || (c >= 'a' && c <= 'f'))) return false;
    }
    for (size_t i = 14; i < value.uri.size(); ++i) {
        const char c = value.uri[i];
        if (!((c >= '0' && c <= '9') || (c >= 'A' && c <= 'Z') || (c >= 'a' && c <= 'z'))) return false;
    }
    return true;
}
inline bool matches(const Identity &owned, const Identity &echo) noexcept {
    return valid(owned) && valid(echo) && owned.token == echo.token &&
        owned.sessionID == echo.sessionID && owned.contextURI == echo.contextURI &&
        owned.playbackID == echo.playbackID && owned.uri == echo.uri &&
        owned.uid == echo.uid && owned.controlRevision == echo.controlRevision;
}
// Only these fields have a fresh native source witness. A changed Main
// playbackID or a different pointer alone is not proof that the old source ended.
inline bool nativeOccurrenceChanged(const Identity &owned, const Identity &current) noexcept {
    return owned.sessionID != current.sessionID || owned.contextURI != current.contextURI ||
        owned.uri != current.uri || owned.uid != current.uid;
}
struct EndedEvidence {
    bool receiptApplied = false, receiptUnknown = true;
    bool admissionOpen = false, restorationAdmissionBound = false, controlChangeAuthorized = false, sourceIdentityChanged = false;
    bool currentSourceBound = false, currentMapMatches = false, controllerURIMatches = false;
    bool nativeMapCopied = false, nativeMapTransactionAbsent = false, sourceIdentityRechecked = false;
    bool protectedCachesReadable = false, ownedRecipeAbsent = false, controlMatches = false;
    bool protectedCachesRechecked = false;
};
inline bool maySettleEnded(const Identity &owned, const Identity &echo,
                          const EndedEvidence &evidence) noexcept {
    return matches(owned, echo) && evidence.receiptApplied && !evidence.receiptUnknown &&
        evidence.admissionOpen && evidence.restorationAdmissionBound && evidence.controlChangeAuthorized && evidence.sourceIdentityChanged &&
        evidence.currentSourceBound && evidence.nativeMapCopied && evidence.nativeMapTransactionAbsent &&
        evidence.sourceIdentityRechecked && evidence.currentMapMatches && evidence.controllerURIMatches &&
        evidence.protectedCachesReadable && evidence.protectedCachesRechecked &&
        evidence.ownedRecipeAbsent && evidence.controlMatches;
}
} // namespace sg_current_refresh_receipt
