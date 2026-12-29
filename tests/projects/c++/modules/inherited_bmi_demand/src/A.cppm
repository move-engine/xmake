export module A;
import B;
export constexpr Value value{base + 1};
export template<int N> struct Number { static constexpr int value = N; };
export using Selected = Number<base + 1>;
export int answer();
