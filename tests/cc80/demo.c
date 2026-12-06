/* cc80 demo: sieve of Eratosthenes under CP/M 2.2 */
int main() {
    int flags[100];
    int i;
    int j;
    for (i = 0; i < 100; i = i + 1)
        flags[i] = 1;
    for (i = 2; i < 100; i = i + 1)
        if (flags[i])
            for (j = i * i; j < 100; j = j + i)
                flags[j] = 0;
    puts("Primes below 100:\n");
    for (i = 2; i < 100; i = i + 1)
        if (flags[i]) {
            printnum(i);
            putchar(' ');
        }
    putchar('\n');
    return 0;
}
