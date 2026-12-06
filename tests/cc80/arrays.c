int main() {
    int i;
    int sum;
    int a[5];
    a[0] = 10; a[1] = 20; a[2] = 30; a[3] = 40; a[4] = 50;
    sum = 0;
    for (i = 0; i < 5; i = i + 1)
        sum = sum + a[i];
    printnum(sum);
    putchar('\n');
    return 0;
}
