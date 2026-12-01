/* Replay of simulated EIS readings through the firmware (eis_cal_fit_node/add/apply, bit-exact).
 * Input (gen_fw_fixture.py, ~/chips/castalia/simruns/char_20261129_eis_cal/data/fw_replay_*.txt):
 *   R <proc> f_mhz zat.re zat.im zam.re zam.im zbt.re zbt.im zbm.re zbm.im   reference nodes
 *   P <proc> <vdd> <temp> <load> f_mhz zt.re zt.im zm.re zm.im               gain-ranged code-0 points
 * Output: per process point the worst |Z| % and phase deg, raw and calibrated, for f <= 5.05,
 * 20 and 28.2 kHz.  build: cc -std=c99 -I.. ../eis_cal.c eis_cal_replay.c -lm */
#include <stdio.h>
#include <string.h>
#include <math.h>
#include "eis_cal.h"

#define MAXP 64
static struct { char proc[16]; eis_cal_t cal; } P[MAXP];
static int np;

static eis_cal_t *find(const char *proc, int create)
{
    int i;
    for (i = 0; i < np; i++) if (!strcmp(P[i].proc, proc)) return &P[i].cal;
    if (!create || np == MAXP) return 0;
    strncpy(P[np].proc, proc, sizeof(P[np].proc) - 1);
    eis_cal_init(&P[np].cal);
    return &P[np++].cal;
}

static double ph(double re, double im, double tre, double tim)   /* arg(z / zt), deg */
{
    return atan2(im * tre - re * tim, re * tre + im * tim) * 180.0 / 3.14159265358979323846;
}
static double mg(double re, double im, double tre, double tim)
{
    return 100.0 * (hypot(re, im) / hypot(tre, tim) - 1.0);
}

int main(int argc, char **argv)
{
    FILE *fh = argc > 1 ? fopen(argv[1], "r") : 0;
    char line[256], key[64] = "", cur[64] = "";
    static const double B[3] = { 5050.0, 20000.0, 28200.0 };
    double w[3][4] = { { 0 } }, gw[3][4] = { { 0 } };
    int b;
    if (!fh) { fprintf(stderr, "usage: %s fw_replay.txt\n", argv[0]); return 2; }
    printf("%-22s %s\n", "point", "<=5.05k: raw %, raw deg, cal %, cal deg | <=20k | <=28.2k");
    while (fgets(line, sizeof line, fh)) {
        char proc[16], vdd[16], temp[16], load[16];
        unsigned f;
        int a[8], k;
        if (line[0] == 'R' && sscanf(line, "R %15s %u %d %d %d %d %d %d %d %d", proc, &f, &a[0], &a[1], &a[2],
                                     &a[3], &a[4], &a[5], &a[6], &a[7]) == 10) {
            eis_z_t at = { a[0], a[1] }, am = { a[2], a[3] }, bt = { a[4], a[5] }, bm = { a[6], a[7] };
            eis_cal_node_t nd;
            eis_cal_t *c = find(proc, 1);
            if (eis_cal_fit_node(f, at, am, bt, bm, &nd) || eis_cal_add(c, &nd)) {
                printf("fit failed %s %u\n", proc, f);
                return 1;
            }
        } else if (line[0] == 'P' && sscanf(line, "P %15s %15s %15s %15s %u %d %d %d %d", proc, vdd, temp, load, &f,
                                            &a[0], &a[1], &a[2], &a[3]) == 9) {
            eis_cal_t *c = find(proc, 0);
            eis_z_t z = { a[2], a[3] };
            double e[4];
            snprintf(key, sizeof key, "%s %s %s", proc, vdd, temp);
            if (strcmp(key, cur)) {
                if (cur[0]) {
                    printf("%-22s", cur);
                    for (b = 0; b < 3; b++) printf(" %+.3f %+.3f %+.4f %+.4f |", w[b][0], w[b][1], w[b][2], w[b][3]);
                    printf("\n");
                }
                memset(w, 0, sizeof w);
                strcpy(cur, key);
            }
            if (!c || eis_cal_check(c)) { printf("no table for %s\n", proc); return 1; }
            e[0] = mg(a[2], a[3], a[0], a[1]);
            e[1] = ph(a[2], a[3], a[0], a[1]);
            if (eis_cal_apply(c, f, 0, &z) != 0) { printf("uncovered %s %u\n", proc, f); return 1; }
            e[2] = mg(z.re, z.im, a[0], a[1]);
            e[3] = ph(z.re, z.im, a[0], a[1]);
            for (b = 0; b < 3; b++)
                if (f <= B[b] * 1e3)
                    for (k = 0; k < 4; k++) {
                        if (fabs(e[k]) > fabs(w[b][k])) w[b][k] = e[k];
                        if (fabs(e[k]) > fabs(gw[b][k])) gw[b][k] = e[k];
                    }
        }
    }
    if (cur[0]) {
        printf("%-22s", cur);
        for (b = 0; b < 3; b++) printf(" %+.3f %+.3f %+.4f %+.4f |", w[b][0], w[b][1], w[b][2], w[b][3]);
        printf("\n");
    }
    printf("%-22s", "WORST");
    for (b = 0; b < 3; b++) printf(" %+.3f %+.3f %+.4f %+.4f |", gw[b][0], gw[b][1], gw[b][2], gw[b][3]);
    printf("\n");
    fclose(fh);
    return 0;
}
