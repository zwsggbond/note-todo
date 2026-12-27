#include "../src/update_lifecycle.h"
#ifdef NDEBUG
#undef NDEBUG
#endif
#include <cassert>
#include <initializer_list>
#include <thread>
#include <future>

using update_lifecycle::Event;
using update_lifecycle::State;

void testPendingDelivery() {
    update_lifecycle::PendingEvents pending;
    State state;
    state.transition(Event::ManualBegin);
    auto notifyWithFailedSignal = [&](Event event) {
        pending.push(event);
        return false; // Model a timed-out wakeup: no handler has run yet.
    };
    assert(!notifyWithFailedSignal(Event::Found));
    assert(!notifyWithFailedSignal(Event::Dismissed));
    assert(state.checkInFlight); // Producer never mutates the UI-owned reducer.
    auto recovered = pending.drain();
    assert(recovered.size() == 2);
    assert(recovered[0].event == Event::Found && recovered[1].event == Event::Dismissed);
    for (const auto &record : recovered) state.transition(record.event);
    assert(state.gate() && state.busy() && !state.manualDialog);
    using Delivery = update_lifecycle::PendingEvents::Delivery;
    auto foundTicket = recovered.front().ticket;
    assert(pending.wait(foundTicket, std::chrono::milliseconds(0)) == Delivery::Pending);
    pending.acknowledge(recovered.back().ticket); // After reducer and native panel-level application.
    assert(pending.wait(foundTicket, std::chrono::milliseconds(0)) == Delivery::Applied);
    assert(pending.drain().empty()); // A late synchronous send or fallback consumes nothing twice.
    pending.push(Event::Cancelled);
    pending.push(Event::Dismissed);
    for (const auto &record : pending.drain()) state.transition(record.event);
    assert(!state.busy());
    assert(pending.drain().empty());

    for (Event terminal : {Event::NotFound, Event::Error}) {
        state.transition(Event::AutoBegin);
        assert(!notifyWithFailedSignal(terminal));
        for (const auto &record : pending.drain()) state.transition(record.event);
        assert(!state.busy());
    }
    pending.push(Event::Found);
    pending.clear(); // Shutdown explicitly abandons events after detaching the owner.
    assert(pending.drain().empty());

    auto ticket = pending.push(Event::Found);
    auto waiting = std::async(std::launch::async, [&] { return pending.wait(ticket, std::chrono::seconds(5)); });
    auto drained = pending.drain();
    assert(pending.wait(ticket, std::chrono::milliseconds(0)) == Delivery::Pending);
    pending.acknowledge(drained.back().ticket);
    assert(waiting.get() == Delivery::Applied);
    auto cancelled = pending.push(Event::Dismissed);
    auto closing = std::async(std::launch::async, [&] { return pending.wait(cancelled, std::chrono::seconds(5)); });
    pending.drain(); // Detach also cancels an already-drained but not-yet-applied batch.
    pending.clear();
    assert(closing.get() == Delivery::Cancelled);
    auto nextGeneration = pending.push(Event::Found);
    pending.acknowledge(cancelled); // An old handler cannot acknowledge a new owner's work.
    assert(pending.wait(nextGeneration, std::chrono::milliseconds(0)) == Delivery::Pending);
    pending.clear();

    auto oldEpoch = pending.epoch();
    pending.clear();
    auto current = pending.push(Event::NotFound);
    assert(!pending.push(Event::Found, oldEpoch)); // Old sender cannot enqueue into a new owner.
    auto currentBatch = pending.drain();
    assert(currentBatch.size() == 1 && currentBatch[0].event == Event::NotFound);
    pending.acknowledge(current);

    std::vector<std::thread> producers;
    for (int i = 0; i < 4; ++i)
        producers.emplace_back([&] {
            for (int n = 0; n < 1000; ++n) pending.push(Event::NotFound);
        });
    for (auto &producer : producers) producer.join();
    auto concurrent = pending.drain();
    assert(concurrent.size() == 4000);
    for (size_t i = 1; i < concurrent.size(); ++i)
        assert(concurrent[i].ticket.sequence == concurrent[i - 1].ticket.sequence + 1);
    assert(pending.drain().empty());
}

int main() {
    testPendingDelivery();
    State race;
    assert(race.transition(Event::ManualBegin));
    assert(race.checkInFlight && race.manualDialog && race.gate() && race.busy());
    assert(!race.transition(Event::ManualBegin) && !race.transition(Event::AutoBegin));
    race.transition(Event::Found);
    assert(!race.checkInFlight && race.foundHeld && race.gate());
    race.transition(Event::Dismissed); // Old checking dialog closes before new available UI appears.
    assert(race.gate() && race.busy() && !race.manualDialog);
    assert(!race.transition(Event::AutoBegin));
    race.transition(Event::Cancelled);
    assert(race.finalClose && race.gate());
    race.transition(Event::Dismissed);
    assert(!race.gate() && !race.busy());

    State sameWindow;
    sameWindow.transition(Event::ManualBegin);
    sameWindow.transition(Event::Found);
    sameWindow.transition(Event::Cancelled);
    assert(sameWindow.gate());
    sameWindow.transition(Event::Dismissed);
    assert(!sameWindow.busy());

    State earlyClose;
    earlyClose.transition(Event::ManualBegin);
    earlyClose.transition(Event::Dismissed);
    assert(!earlyClose.gate() && earlyClose.checkInFlight && earlyClose.busy());
    assert(!earlyClose.transition(Event::ManualBegin));
    earlyClose.transition(Event::Found);
    assert(earlyClose.gate() && earlyClose.foundHeld);
    earlyClose.transition(Event::Cancelled);
    earlyClose.transition(Event::Dismissed);
    assert(!earlyClose.busy());

    for (Event terminal : {Event::NotFound, Event::Error}) {
        State manual;
        manual.transition(Event::ManualBegin);
        manual.transition(terminal);
        assert(!manual.checkInFlight && manual.gate() && manual.busy());
        manual.transition(Event::Dismissed);
        assert(!manual.busy());
        State automatic;
        automatic.transition(Event::AutoBegin);
        assert(automatic.checkInFlight && !automatic.gate());
        assert(!automatic.transition(Event::ManualBegin));
        automatic.transition(terminal);
        assert(!automatic.busy());
    }

    State download;
    download.transition(Event::AutoBegin);
    download.transition(Event::Found);
    assert(download.gate());
    download.transition(Event::Error); // Error UI remains visible and closes without Cancelled.
    assert(download.finalClose && download.gate());
    download.transition(Event::Dismissed);
    assert(!download.busy());
    assert(download.transition(Event::ManualBegin));
    assert(download.checkInFlight && download.manualDialog && !download.finalClose);

    assert(update_lifecycle::automaticDue(100000, -1));
    assert(update_lifecycle::automaticDue(100000, 0));
    assert(!update_lifecycle::automaticDue(100000, 99999));
    assert(!update_lifecycle::automaticDue(100000, 100001));
    assert(!update_lifecycle::automaticDue(100000, 13601));
    assert(update_lifecycle::automaticDue(100000, 13600));
}
