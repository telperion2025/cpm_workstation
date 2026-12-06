int main() {
    int flags[10];
    int i;
    int sum;
    for (i = 0; i < 10; i = i + 1)
        flags[i] = i;
    sum = 0;
    for (i = 0; i < 10; i = i + 1)
        sum = sum + flags[i];
    printnum(sum);
    putchar('\n');
    return 0;
}
