int main() {
    int flags[100];
    int i;
    int j;
    int count;
    for (i = 0; i < 100; i = i + 1)
        flags[i] = 1;
    for (i = 2; i < 100; i = i + 1)
        if (flags[i])
            for (j = i * i; j < 100; j = j + i)
                flags[j] = 0;
    count = 0;
    for (i = 2; i < 100; i = i + 1)
        if (flags[i])
            count = count + 1;
    printnum(count);
    putchar('\n');
    return 0;
}
