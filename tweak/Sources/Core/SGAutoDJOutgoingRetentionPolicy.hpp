#pragma once
#include <algorithm>
#include <iterator>
#include <string>
#include <utility>
#include <vector>

namespace sg_outgoing_retention {
enum class Action { refuse, retained, reapply, reapplyRecognizedNativeReplay };
// Spotify can replay the complete original map over the selected recipe,
// leaving selected-only FX keys in place. Both inputs have unique sorted keys.
using Rows = std::vector<std::pair<std::string, std::string>>;
inline bool matchesBaselineReplay(const Rows& live, const Rows& baseline, const Rows& selected) {
    Rows replay;
    std::set_union(baseline.begin(), baseline.end(), selected.begin(), selected.end(),
                   std::back_inserter(replay),
                   [](const Rows::value_type& a, const Rows::value_type& b) { return a.first < b.first; });
    return replay == live;
}
// A recognized native replay may preserve selected-only effect keys while
// restoring baseline values. It authorizes a bounded rewrite of the owned
// selected map, never successful retention by itself.
inline bool baselineReplayRetainsEffectFamily(const Rows& live, const Rows& baseline,
                                              const Rows& selected, const char* family) {
    if (!family || !matchesBaselineReplay(live, baseline, selected)) return false;
    const std::string prefix = std::string("audio.fade_out_") + family + "_";
    bool sawSelectedFamilyValue = false;
    for (const auto& row : selected) {
        if (row.first.compare(0, prefix.size(), prefix) != 0) continue;
        auto old = std::lower_bound(baseline.begin(), baseline.end(), row.first,
            [](const Rows::value_type& item, const std::string& key) { return item.first < key; });
        if (old != baseline.end() && old->first == row.first && old->second == row.second) continue;
        sawSelectedFamilyValue = true;
        auto current = std::lower_bound(live.begin(), live.end(), row.first,
            [](const Rows::value_type& item, const std::string& key) { return item.first < key; });
        if (current == live.end() || current->first != row.first || current->second != row.second) return false;
    }
    return sawSelectedFamilyValue;
}
// Caller proves the live occurrence, owner, revision and empty overlay first.
// Selected timing alone never proves the associated recipe metadata survived.
inline Action decide(bool baselineMap, bool selectedMap, bool baselineTiming,
                     bool selectedTiming, bool permitReapply,
                     bool recognizedEffectReplay = false) {
    if (selectedMap && selectedTiming) return Action::retained;
    if (!permitReapply && selectedTiming && recognizedEffectReplay) return Action::reapplyRecognizedNativeReplay;
    if (!permitReapply || (!baselineMap && !selectedMap)) return Action::refuse;
    if (baselineTiming || (baselineMap && selectedTiming)) return Action::reapply;
    return Action::refuse;
}
}
