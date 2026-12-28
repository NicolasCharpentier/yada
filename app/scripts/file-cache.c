// Share of a file held in the macOS disk cache; `-e` evicts it (no sudo, and for that file only).
// Built by bundle-trial.sh.
#include <fcntl.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/mman.h>
#include <sys/stat.h>
#include <unistd.h>
int main(int n, char **a) {
    int empty_out = n > 1 && !strcmp(a[1], "-e");
    for (int i = 1 + empty_out; i < n; i++) {
        int f = open(a[i], O_RDONLY);
        struct stat s;
        if (f < 0 || fstat(f, &s)) { perror(a[i]); return 1; }
        void *p = mmap(NULL, s.st_size, PROT_READ, MAP_SHARED, f, 0);
        if (p == MAP_FAILED) { perror(a[i]); return 1; }
        if (empty_out && msync(p, s.st_size, MS_INVALIDATE)) perror("msync");
        size_t t = getpagesize(), k = (s.st_size + t - 1) / t, la = 0;
        char *v = malloc(k);
        if (mincore(p, s.st_size, v)) { perror("mincore"); return 1; }
        for (size_t j = 0; j < k; j++) la += v[j] & 1;
        printf("%3zu %% cached · %s\n", la * 100 / k, strrchr(a[i], '/') ? strrchr(a[i], '/') + 1 : a[i]);
        munmap(p, s.st_size);
        close(f);
        free(v);
    }
}
