int main() {
    int i;
    int j;
    for (i = 2; i < 8; i = i + 1)
        for (j = i * i; j < 50; j = j + i)
            printnum(j);
    putchar('\n');
    return 0;
}
