#pragma once
#include <cstdint>
#include <chrono>
#include <condition_variable>
#include <mutex>
#include <optional>
#include <vector>

namespace update_lifecycle {
enum class Event { ManualBegin, AutoBegin, Found, NotFound, Error, Cancelled, Dismissed };
class PendingEvents {
    std::mutex mutex;
    std::condition_variable changed;
    std::uint64_t generation = 0, issued = 0, acknowledged = 0;
public:
    struct Ticket { std::uint64_t generation, sequence; };
    struct Record { Event event; Ticket ticket; };
    enum class Delivery { Pending, Applied, Cancelled };
    std::uint64_t epoch() {
        std::lock_guard<std::mutex> lock(mutex);
        return generation;
    }
    std::optional<Ticket> push(Event event, std::uint64_t expectedEpoch) {
        std::lock_guard<std::mutex> lock(mutex);
        if (expectedEpoch != generation) return std::nullopt;
        Ticket ticket{generation, ++issued};
        events.push_back({event, ticket});
        return ticket;
    }
    Ticket push(Event event) {
        std::lock_guard<std::mutex> lock(mutex);
        Ticket ticket{generation, ++issued};
        events.push_back({event, ticket});
        return ticket;
    }
    std::vector<Record> drain() {
        std::vector<Record> batch;
        std::lock_guard<std::mutex> lock(mutex);
        batch.swap(events);
        return batch;
    }
    // The sole UI consumer acknowledges a FIFO prefix only after applying its
    // reducer state and window level. Duplicate/late wakeups contain no events.
    void acknowledge(Ticket ticket) {
        {
            std::lock_guard<std::mutex> lock(mutex);
            if (ticket.generation == generation && ticket.sequence > acknowledged)
                acknowledged = ticket.sequence;
        }
        changed.notify_all();
    }
    Delivery wait(Ticket ticket, std::chrono::milliseconds timeout) {
        std::unique_lock<std::mutex> lock(mutex);
        changed.wait_for(lock, timeout, [&] {
            return ticket.generation != generation || ticket.sequence <= acknowledged;
        });
        if (ticket.generation != generation) return Delivery::Cancelled;
        return ticket.sequence <= acknowledged ? Delivery::Applied : Delivery::Pending;
    }
    void clear() {
        {
            std::lock_guard<std::mutex> lock(mutex);
            events.clear();
            ++generation;
            issued = acknowledged = 0;
        }
        changed.notify_all();
    }
private:
    std::vector<Record> events;
};
// One host-owned check at a time. WinSparkle 0.9.4 reports Found before its UI
// thread processes the new result. A dismissal alone can therefore belong to
// the old checking dialog; only Cancelled (or a download Error) marks final close.
struct State {
    bool checkInFlight = false, manualDialog = false, foundHeld = false, finalClose = false;
    bool gate() const { return manualDialog || foundHeld; }
    bool busy() const { return checkInFlight || gate(); }
    bool transition(Event event) {
        switch (event) {
        case Event::ManualBegin:
        case Event::AutoBegin:
            if (busy()) return false;
            checkInFlight = true;
            manualDialog = event == Event::ManualBegin;
            foundHeld = finalClose = false;
            break;
        case Event::Found:
            checkInFlight = false;
            foundHeld = true;
            finalClose = false;
            break;
        case Event::NotFound:
            checkInFlight = false;
            break;
        case Event::Error:
            checkInFlight = false;
            finalClose = foundHeld;
            break;
        case Event::Cancelled:
            finalClose = true;
            break;
        case Event::Dismissed:
            manualDialog = false;
            if (finalClose) foundHeld = finalClose = false;
            break;
        }
        return true;
    }
};
inline bool automaticDue(std::int64_t now, std::int64_t lastCheck) {
    return now > 0 && (lastCheck <= 0 || (now >= lastCheck && now - lastCheck >= 86400));
}
}
