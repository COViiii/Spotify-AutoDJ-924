#pragma once
#include <algorithm>
#include <cstdint>
#include <string>
#include <utility>
#include <vector>

namespace sg_native_reverb_base_audition {
using Rows=std::vector<std::pair<std::string,std::string>>;
inline const std::vector<std::string>& baselineKeys(){
    static const std::vector<std::string> keys={
        "audio.fade_out_curves","audio.fade_out_duration","audio.fade_out_eq_low_gain_curves",
        "audio.fade_out_filter_cutoff_curves","audio.fade_out_filter_resonance_curves","audio.fade_out_start_time"};
    return keys;
}
inline const std::vector<std::string>& reverbKeys(){
    static const std::vector<std::string> keys={
        "audio.fade_out_reverb_brightness_curves","audio.fade_out_reverb_damping_curves",
        "audio.fade_out_reverb_decay_time_curves","audio.fade_out_reverb_dry_wet_curves",
        "audio.fade_out_reverb_room_size_curves","audio.fade_out_reverb_send_level_curves"};
    return keys;
}
inline bool sortedUnique(const Rows&rows){
    return std::adjacent_find(rows.begin(),rows.end(),[](const auto&a,const auto&b){return a.first>=b.first;})==rows.end();
}
inline bool exactKeys(const Rows&rows,const std::vector<std::string>&keys){
    if(!sortedUnique(rows)||rows.size()!=keys.size())return false;
    for(size_t i=0;i<keys.size();++i)if(rows[i].first!=keys[i]||rows[i].second.empty())return false;
    return true;
}
inline bool integerValue(const Rows&rows,const char*key,int32_t expected){
    auto it=std::lower_bound(rows.begin(),rows.end(),std::string(key),[](const auto&row,const std::string&k){return row.first<k;});
    if(it==rows.end()||it->first!=key||it->second.empty())return false;
    int64_t value=0;for(char c:it->second){if(c<'0'||c>'9'||value>(INT32_MAX-(c-'0'))/10)return false;value=value*10+(c-'0');}
    return value==expected;
}
// Build a diagnostic-only native outgoing map. Keep the exact six-field base,
// require its timing to match the selected cue, and take only six outgoing
// reverb rows from the selected recipe. The selected recipe's fader/EQ rows
// are deliberately not copied over the native base.
inline bool build(const Rows&baseline,const Rows&selected,int32_t cue,int32_t duration,Rows&out){
    if(cue<0||duration<250||duration>32000||!exactKeys(baseline,baselineKeys())||
       !integerValue(baseline,"audio.fade_out_start_time",cue)||
       !integerValue(baseline,"audio.fade_out_duration",duration)||
       !sortedUnique(selected)||!integerValue(selected,"audio.fade_out_start_time",cue)||
       !integerValue(selected,"audio.fade_out_duration",duration))return false;
    std::vector<std::string>allowed=baselineKeys();
    allowed.erase(std::remove(allowed.begin(),allowed.end(),"audio.fade_out_filter_cutoff_curves"),allowed.end());
    allowed.erase(std::remove(allowed.begin(),allowed.end(),"audio.fade_out_filter_resonance_curves"),allowed.end());
    allowed.push_back("audio.fade_out_reverb_brightness_curves");
    allowed.push_back("audio.fade_out_reverb_damping_curves");
    allowed.push_back("audio.fade_out_reverb_decay_time_curves");
    allowed.push_back("audio.fade_out_reverb_dry_wet_curves");
    allowed.push_back("audio.fade_out_reverb_room_size_curves");
    allowed.push_back("audio.fade_out_reverb_send_level_curves");
    std::sort(allowed.begin(),allowed.end());
    if(!exactKeys(selected,allowed))return false;
    Rows result=baseline;
    for(const auto&row:selected)if(row.first.rfind("audio.fade_out_reverb_",0)==0)result.push_back(row);
    std::sort(result.begin(),result.end(),[](const auto&a,const auto&b){return a.first<b.first;});
    if(result.size()!=12||!sortedUnique(result))return false;
    out=std::move(result);return true;
}
}
