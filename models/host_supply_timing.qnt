// -*- mode: Quint -*-
// Reply timing (D-112 (1)) for the reply_at_arrival control: the reply counts
// from the send time, so a host that answers late is still fenced first. Kept
// apart from host_supply_scenarios: only the control reaches its end.

module host_supply_timing {
const SCEN: str
import host_supply_model(MUTANT = SCEN).* from "./host_supply"

// Reply timing (D-112 (1)): the reply counts from its send time. With arrival
// time the host looks alive at 6 and the CP declares it silent while it runs.
run replyArrivalTest =
  init
    .then(submit(0)).then(grant(0))
    .then(join(0, 0)).then(ready(0))
    .then(tick).then(heartbeat(0)).then(receiveHb({ h: 0, sent: 1 }))
    .then(tick).then(tick).then(receiveAck({ h: 0, sent: 1 }))
    .then(tick).then(tick).then(tick)
    .then(declareSilent(0))
    .expect(selfFenceFirst)
}

module host_supply_timing_mutant_reply_at_arrival { import host_supply_timing(SCEN = "reply_at_arrival").* }
