#pragma once
#include <atomic>
#include <cmath>
namespace sg_current_refresh_job {
inline bool windowOpen(double now,double captured,double expires)noexcept{return std::isfinite(now)&&std::isfinite(captured)&&std::isfinite(expires)&&captured>=0&&expires>captured&&expires-captured<=2&&now>=captured&&now<expires;}
enum Phase:int{Queued=0,Admitted=1,Finished=2,Cancelled=3};
struct State {
 std::atomic<int>phase{Queued};std::atomic<bool>timedOut{false};
 bool admit()noexcept{int p=Queued;return phase.compare_exchange_strong(p,Admitted,std::memory_order_acq_rel);}
 bool cancelQueued()noexcept{timedOut.store(true,std::memory_order_release);int p=Queued;return phase.compare_exchange_strong(p,Cancelled,std::memory_order_acq_rel);}
 bool queued()const noexcept{return phase.load(std::memory_order_acquire)==Queued;}
 void finish()noexcept{int p=phase.load(std::memory_order_acquire);while(p!=Cancelled&&!phase.compare_exchange_weak(p,Finished,std::memory_order_acq_rel)){} }
};
static_assert(ATOMIC_INT_LOCK_FREE==2&&ATOMIC_BOOL_LOCK_FREE==2,"job admission must be lock-free");
}
