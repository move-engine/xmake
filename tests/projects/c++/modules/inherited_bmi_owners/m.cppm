export module owner_m;
import owner_a;

extern "C" int m_value() { return a_value() + 1; }
