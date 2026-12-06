int main() {
    int a;
    a = 500;
    if (a < 600) puts("A\n"); else puts("a\n");
    if (a < 400) puts("b\n"); else puts("B\n");
    if (a > 600) puts("c\n"); else puts("C\n");
    if (a > 400) puts("D\n"); else puts("d\n");
    if (a <= 500) puts("E\n"); else puts("e\n");
    if (a <= 499) puts("f\n"); else puts("F\n");
    if (a >= 500) puts("G\n"); else puts("g\n");
    if (a >= 501) puts("h\n"); else puts("H\n");
    if (a == 500) puts("I\n"); else puts("i\n");
    if (a == 501) puts("j\n"); else puts("J\n");
    if (a != 501) puts("K\n"); else puts("k\n");
    if (a != 500) puts("l\n"); else puts("L\n");
    if (a < 40000) puts("M\n"); else puts("m\n");
    if (40000 < a) puts("n\n"); else puts("N\n");
    return 0;
}
