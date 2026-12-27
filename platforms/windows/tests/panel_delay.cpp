#include "../src/panel_delay.h"
#ifdef NDEBUG
#undef NDEBUG // CTest also runs this executable in Release builds.
#endif
#include <cassert>

int main() {
    using namespace panel_delay;
    assert(parse(L"0.18") == 180);
    assert(parse(L" 1.25 ") == 1250);
    assert(parse(L"0") == 0);
    assert(parse(L"10.00") == 10000);
    assert(parse(L"12.35") == 10000);
    assert(parse(L"-0.20") == 0);
    assert(parse(L"999999999999999999999999") == 10000);
    for (auto text : {L"", L" ", L"NaN", L"inf", L"1e3", L"0.123", L"1.2.3", L"2seconds", L"--1"})
        assert(!parse(text));
    assert(format(180) == L"0.18");
    assert(format(300) == L"0.30");
    assert(format(10000) == L"10.00");
    assert(step(180, 1) == 230);
    assert(step(180, -1) == 130);
    assert(step(20, -1) == 0);
    assert(step(9980, 1) == 10000);
}
