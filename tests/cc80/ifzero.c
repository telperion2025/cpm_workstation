int main() {
    int flags[4];
    flags[0] = 1;
    flags[1] = 0;
    flags[2] = 1;
    flags[3] = 1;
    if (flags[1])
        puts("BAD\n");
    if (flags[2])
        puts("OK\n");
    return 0;
}
