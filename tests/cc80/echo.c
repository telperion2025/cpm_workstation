int main() {
    int c;
    puts("Type chars, X to quit:\n");
    while (1) {
        c = getchar();
        if (c == 'X') break;
        putchar(c);
    }
    return 0;
}
