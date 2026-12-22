/* VestaRV: reference vector generator for fpu_tb.vhd.
 *
 * Expected values come from an exact integer model of IEEE 754 single precision (ref_*).
 * In the four modes x86 has, every vector is also run on the host (SSE only, x87
 * forbidden) and the generator aborts if value or flags disagree. RMM has no x86 mode, so it
 * rests on the model alone, which differs from the checked modes in one line of round_up().
 * Underflow is tininess after rounding, as RISC-V requires.
 *
 * Line format (single-space separated, fixed width):
 *   K OO R AAAAAAAA BBBBBBBB CCCCCCCC RRRRRRRR FF
 *   K  = kind: 0 multi-cycle fpu, 1 combinational fpu_simple
 *   OO = op code (2-digit decimal)
 *   R  = rounding mode 0..4 (RNE RTZ RDN RUP RMM); ignored by fpu_simple
 *   A/B/C/RRRRRRRR = 8-hex operands + expected result
 *   FF = expected flags {NV,DZ,OF,UF,NX} as 2 hex (bit4..bit0)
 *
 * multi op codes : 0 FADD 1 FSUB 2 FMUL 3 FDIV 4 FSQRT 5 FMADD 6 FMSUB
 *                  7 FNMSUB 8 FNMADD 9 FCVT_W_S 10 FCVT_WU_S 11 FCVT_S_W 12 FCVT_S_WU
 * simple op codes: 0 FSGNJ 1 FSGNJN 2 FSGNJX 3 FEQ 4 FLT 5 FLE 6 FMIN 7 FMAX 8 FCLASS
 */
#include <stdio.h>
#include <stdlib.h>
#include <stdint.h>
#include <string.h>
#include <math.h>
#include <fenv.h>
#include <xmmintrin.h>
#pragma STDC FENV_ACCESS ON

/* op codes */
enum { FADD,FSUB,FMUL,FDIV,FSQRT,FMADD,FMSUB,FNMSUB,FNMADD,
       FCVT_W_S,FCVT_WU_S,FCVT_S_W,FCVT_S_WU };
enum { SGNJ,SGNJN,SGNJX,FEQ,FLT,FLE,FMIN,FMAX,FCLASS };
enum { RNE,RTZ,RDN,RUP,RMM };
enum { NX=1,UF=2,OF=4,DZ=8,NV=16 };
#define QNAN 0x7FC00000u
#define INF  0x7F800000u

#define NRAND 1500       /* rounds of the constrained-random classes per rounding mode */

typedef unsigned __int128 u128;
typedef struct { uint32_t v; int fl; } res_t;
typedef struct { int s,e; uint32_t m; } num_t;      /* (-1)^s * m * 2^e, m in [2^23, 2^24) or 0 */

static FILE *out;
static long counts[64];

static float b2f(uint32_t b){ float f; memcpy(&f,&b,4); return f; }
static uint32_t f2b(float f){ uint32_t b; memcpy(&b,&f,4); return b; }
static int is_nan_b(uint32_t x){ return (x&0x7FFFFFFF)>INF; }
static int is_snan(uint32_t x){ return is_nan_b(x)&&!((x>>22)&1); }
static int is_inf_b(uint32_t x){ return (x&0x7FFFFFFF)==INF; }
static int is_zero_b(uint32_t x){ return (x&0x7FFFFFFF)==0; }
static int is_sub_b(uint32_t x){ return !is_zero_b(x)&&!(x&INF); }

static void emit(int kind,int op,int rm,uint32_t a,uint32_t b,uint32_t c,
                 uint32_t res,int flags){
    fprintf(out,"%d %02d %d %08X %08X %08X %08X %02X\n",
            kind,op,rm,a,b,c,res,flags&0xFF);
    counts[op&63]++;
}

/* ---- exact model ---- */
static int nbits(u128 x){ int n=0; while(x){ n++; x>>=1; } return n; }

static num_t num(uint32_t x){
    num_t n={x>>31,(int)((x>>23)&0xFF),x&0x7FFFFF};
    if(n.e) n.m|=0x800000; else n.e=1;
    n.e-=150;
    while(n.m && !(n.m>>23)){ n.m<<=1; n.e--; }
    return n;
}

static int round_up(int rm,int s,int odd,int guard,int sticky){
    switch(rm){
        case RNE: return guard&&(sticky||odd);
        case RDN: return s&&(guard||sticky);
        case RUP: return !s&&(guard||sticky);
        case RMM: return guard;
        default:  return 0;
    }
}

/* Round m*2^e (plus a sticky fraction of one unit) to a multiple of 2^t. */
static u128 round_at(u128 m,int e,int sticky,int t,int rm,int s,int *nx){
    int k=t-e, guard;
    u128 q;
    if(k<=0){ *nx=0; return m<<-k; }
    if(k>127){ guard=0; sticky|=m!=0; q=0; }
    else{
        q=m>>k; guard=(int)(m>>(k-1))&1;
        if(m&(((u128)1<<(k-1))-1)) sticky=1;
    }
    *nx=guard||sticky;
    return q+round_up(rm,s,(int)q&1,guard,sticky);
}

/* m is nonzero, and has at least 26 bits whenever sticky is set. */
static res_t ref_round(int s,u128 m,int e,int sticky,int rm){
    int top=e+nbits(m), nx, dummy;                  /* value < 2^top */
    int t=top-24>-149?top-24:-149;
    u128 q=round_at(m,e,sticky,t,rm,s,&nx);
    u128 u=round_at(m,e,sticky,top-24,rm,s,&dummy); /* unbounded exponent range */
    res_t r;
    if(q>>24){ q>>=1; t++; }
    if((q>>23) && t>104){
        int to_max=rm==RTZ||(rm==RDN&&!s)||(rm==RUP&&s);
        r.v=to_max?INF-1:INF; r.fl=OF|NX;
    }else{
        r.v=(uint32_t)q+((q>>23)?(uint32_t)(t+149)<<23:0);
        r.fl=nx?NX:0;
        if(nx && top-24+nbits(u)<=-126) r.fl|=UF;
    }
    r.v|=(uint32_t)s<<31;
    return r;
}

/* a*b+c with the signs already applied; pure_mul drops the addend. */
static res_t ref_fma(uint32_t a,uint32_t b,uint32_t c,int rm,int pure_mul){
    num_t x=num(a),y=num(b),z=num(c);
    int s=x.s^y.s, inv=(is_inf_b(a)&&is_zero_b(b))||(is_zero_b(a)&&is_inf_b(b));
    if(is_nan_b(a)||is_nan_b(b)||is_nan_b(c)||inv)
        return (res_t){QNAN,(is_snan(a)||is_snan(b)||is_snan(c)||inv)?NV:0};
    if(is_inf_b(a)||is_inf_b(b))
        return (is_inf_b(c)&&z.s!=s)?(res_t){QNAN,NV}:(res_t){(uint32_t)s<<31|INF,0};
    if(is_inf_b(c)) return (res_t){c,0};

    u128 hi=(u128)x.m*y.m, lo=z.m;
    int eh=x.e+y.e, el=z.e, sh=s, sl=z.s;
    if(pure_mul||!lo){
        if(!hi) return (res_t){(uint32_t)(pure_mul||s==z.s?s:rm==RDN)<<31,0};
        return ref_round(s,hi,eh,0,rm);
    }
    if(!hi) return (res_t){c,0};
    if(el>eh){ u128 m=hi; hi=lo; lo=m; int i=eh; eh=el; el=i; i=sh; sh=sl; sl=i; }
    int d=eh-el;
    if(d>70){                                       /* lo is below one unit of hi*2^-22 */
        hi=(hi<<22)-(sh!=sl);
        return ref_round(sh,hi,eh-22,1,rm);
    }
    hi<<=d;
    if(sh==sl) return ref_round(sh,hi+lo,el,0,rm);
    if(hi==lo) return (res_t){(uint32_t)(rm==RDN)<<31,0};
    return hi>lo?ref_round(sh,hi-lo,el,0,rm):ref_round(sl,lo-hi,el,0,rm);
}

static res_t ref_div(uint32_t a,uint32_t b,int rm){
    num_t x=num(a),y=num(b);
    uint32_t s=(uint32_t)(x.s^y.s)<<31;
    if(is_nan_b(a)||is_nan_b(b)) return (res_t){QNAN,(is_snan(a)||is_snan(b))?NV:0};
    if((is_inf_b(a)&&is_inf_b(b))||(!x.m&&!y.m)) return (res_t){QNAN,NV};
    if(is_inf_b(a)) return (res_t){s|INF,0};
    if(!y.m) return (res_t){s|INF,DZ};
    if(is_inf_b(b)||!x.m) return (res_t){s,0};
    u128 n=(u128)x.m<<40;
    return ref_round(x.s^y.s,n/y.m,x.e-y.e-40,n%y.m!=0,rm);
}

static res_t ref_sqrt(uint32_t a,int rm){
    num_t x=num(a);
    if(is_nan_b(a)) return (res_t){QNAN,is_snan(a)?NV:0};
    if(is_zero_b(a)||a==INF) return (res_t){a,0};
    if(x.s) return (res_t){QNAN,NV};
    int k=(x.e&1)?41:40;
    u128 n=(u128)x.m<<k, r=0;
    for(int i=33;i>=0;i--){ u128 t=r|(u128)1<<i; if(t*t<=n) r=t; }
    return ref_round(0,r,(x.e-k)/2,r*r!=n,rm);
}

static res_t ref_arith(int op,int rm,uint32_t a,uint32_t b,uint32_t c){
    const uint32_t N=0x80000000u;
    switch(op){
        case FADD:   return ref_fma(a,0x3F800000,b,rm,0);
        case FSUB:   return ref_fma(a,0x3F800000,b^N,rm,0);
        case FMUL:   return ref_fma(a,b,0,rm,1);
        case FDIV:   return ref_div(a,b,rm);
        case FSQRT:  return ref_sqrt(a,rm);
        case FMADD:  return ref_fma(a,b,c,rm,0);
        case FMSUB:  return ref_fma(a,b,c^N,rm,0);
        case FNMSUB: return ref_fma(a^N,b,c,rm,0);
        default:     return ref_fma(a^N,b,c^N,rm,0);
    }
}

static res_t ref_f2i(int sgn,int rm,uint32_t a){
    num_t x=num(a);
    int neg=x.s&&!is_nan_b(a), nx;
    uint64_t lim=sgn?0x7FFFFFFFull+neg:(neg?0:0xFFFFFFFFull);
    u128 q=x.e>40?(u128)1<<64:round_at(x.m,x.e,0,0,rm,x.s,&nx);
    if(q>lim) return (res_t){sgn?(uint32_t)lim:(neg?0:0xFFFFFFFFu),NV};
    return (res_t){neg?0u-(uint32_t)q:(uint32_t)q,nx?NX:0};
}

static res_t ref_i2f(int sgn,int rm,uint32_t a){
    int neg=sgn&&(a>>31);
    if(!a) return (res_t){0,0};
    return ref_round(neg,neg?0u-a:a,0,0,rm);
}

/* ---- host cross-check ---- */
static const int HOST_RM[]={FE_TONEAREST,FE_TOWARDZERO,FE_DOWNWARD,FE_UPWARD};

static int host_flags(void){
    int x=fetestexcept(FE_ALL_EXCEPT);
    return ((x&FE_INVALID)?NV:0)|((x&FE_DIVBYZERO)?DZ:0)|((x&FE_OVERFLOW)?OF:0)|
           ((x&FE_UNDERFLOW)?UF:0)|((x&FE_INEXACT)?NX:0);
}

/* a*b+c with one rounding: exact product and round-to-odd sum in double, then narrowed */
static float host_fma(float a,float b,float c){
    volatile double p=(double)a*b, s;
    int rm=fegetround();
    feclearexcept(FE_INEXACT);
    s=p+c;
    if(fetestexcept(FE_INEXACT)){
        union { double d; uint64_t u; } o;
        fesetround(FE_TOWARDZERO);
        s=p+c;
        o.d=s; o.u|=1; s=o.d;
        fesetround(rm);
    }
    return (float)s;
}

static res_t host(int op,int rm,uint32_t a,uint32_t b,uint32_t c){
    volatile float fa=b2f(a), fb=b2f(b), fc=b2f(c), fr=0.0f;
    volatile int32_t si=(int32_t)a; volatile uint32_t ui=a;
    res_t r;
    fesetround(HOST_RM[rm]);
    feclearexcept(FE_ALL_EXCEPT);
    switch(op){
        case FADD:      fr=fa+fb; break;
        case FSUB:      fr=fa-fb; break;
        case FMUL:      fr=fa*fb; break;
        case FDIV:      fr=fa/fb; break;
        case FSQRT:     fr=_mm_cvtss_f32(_mm_sqrt_ss(_mm_set_ss(fa))); break;
        case FMADD:     fr=host_fma(fa,fb,fc); break;
        case FMSUB:     fr=host_fma(fa,fb,-fc); break;
        case FNMSUB:    fr=host_fma(-fa,fb,fc); break;
        case FNMADD:    fr=host_fma(-fa,fb,-fc); break;
        case FCVT_S_W:  fr=(float)si; break;
        case FCVT_S_WU: fr=(float)ui; break;
        default:        fr=rintf(fa); break;        /* fcvt.w[u].s: round, then range check */
    }
    r.fl=host_flags();
    fesetround(FE_TONEAREST);
    r.v=isnan(fr)?QNAN:f2b(fr);
    if(op==FCVT_W_S||op==FCVT_WU_S){
        double lo=op==FCVT_W_S?-2147483648.0:0.0, hi=op==FCVT_W_S?2147483647.0:4294967295.0, d=fr;
        if(isnan(fr)||d>hi) return (res_t){op==FCVT_W_S?0x7FFFFFFFu:0xFFFFFFFFu,NV};
        if(d<lo) return (res_t){op==FCVT_W_S?0x80000000u:0u,NV};
        r.v=op==FCVT_W_S?(uint32_t)(int32_t)d:(uint32_t)(int64_t)d;
        r.fl&=NX;
    }
    /* RISC-V raises NV for 0*inf even when the addend is a quiet NaN; x86 may not. */
    if(op>=FMADD&&op<=FNMADD&&((is_zero_b(a)&&is_inf_b(b))||(is_inf_b(a)&&is_zero_b(b)))) r.fl|=NV;
    return r;
}

static void vec(int op,int rm,uint32_t a,uint32_t b,uint32_t c){
    res_t r=op<=FNMADD?ref_arith(op,rm,a,b,c):
            op<=FCVT_WU_S?ref_f2i(op==FCVT_W_S,rm,a):ref_i2f(op==FCVT_S_W,rm,a);
    if(rm!=RMM){
        res_t h=host(op,rm,a,b,c);
        if(h.v!=r.v||h.fl!=r.fl){
            fprintf(stderr,"fpu_vec_gen: op %d rm %d %08X %08X %08X: model %08X/%02X host %08X/%02X\n",
                    op,rm,a,b,c,r.v,r.fl,h.v,h.fl);
            exit(1);
        }
    }
    emit(0,op,rm,a,b,c,r.v,r.fl);
}

/* combinational fpu_simple reference (matches RTL semantics) */
/* ordered less-than for non-NaN */
static int flt_lt(uint32_t a,uint32_t b){
    int sa=a>>31,sb=b>>31; uint32_t ma=a&0x7FFFFFFF,mb=b&0x7FFFFFFF;
    int bothz = is_zero_b(a)&&is_zero_b(b);
    if(sa&&!sb) return !bothz;
    if(!sa&&sb) return 0;
    if(!sa&&!sb) return ma<mb;
    return ma>mb;
}
static void emit_simple(int op,uint32_t a,uint32_t b){
    uint32_t res=0; int flags=0;
    int an=is_nan_b(a), bn=is_nan_b(b), as=is_snan(a), bs=is_snan(b);
    int bothz=is_zero_b(a)&&is_zero_b(b);
    int numeq = (a==b)||bothz;
    switch(op){
        case SGNJ:  res=(b&0x80000000u)|(a&0x7FFFFFFF); break;
        case SGNJN: res=((~b)&0x80000000u)|(a&0x7FFFFFFF); break;
        case SGNJX: res=((a^b)&0x80000000u)|(a&0x7FFFFFFF); break;
        case FEQ:
            if(an||bn){ res=0; if(as||bs) flags=0x10; }
            else res=numeq?1:0;
            break;
        case FLT:
            if(an||bn){ res=0; flags=0x10; }
            else res=flt_lt(a,b)?1:0;
            break;
        case FLE:
            if(an||bn){ res=0; flags=0x10; }
            else res=(flt_lt(a,b)||numeq)?1:0;
            break;
        case FMIN:
            if(an&&bn){ res=0x7FC00000; if(as||bs) flags=0x10; }
            else if(an){ res=b; if(as) flags=0x10; }
            else if(bn){ res=a; if(bs) flags=0x10; }
            else if(bothz&&((a>>31)!=(b>>31))) res=0x80000000u;
            else res=flt_lt(a,b)?a:b;
            break;
        case FMAX:
            if(an&&bn){ res=0x7FC00000; if(as||bs) flags=0x10; }
            else if(an){ res=b; if(as) flags=0x10; }
            else if(bn){ res=a; if(bs) flags=0x10; }
            else if(bothz&&((a>>31)!=(b>>31))) res=0x00000000u;
            else res=flt_lt(a,b)?b:a;
            break;
        case FCLASS:{
            int sa=a>>31; uint32_t cls=0;
            int inf=is_inf_b(a),zero=is_zero_b(a),sub=is_sub_b(a),nan=is_nan_b(a),sn=is_snan(a);
            int norm = !inf&&!zero&&!sub&&!nan;
            if(inf&&sa) cls|=1<<0;
            if(norm&&sa) cls|=1<<1;
            if(sub&&sa) cls|=1<<2;
            if(zero&&sa) cls|=1<<3;
            if(zero&&!sa) cls|=1<<4;
            if(sub&&!sa) cls|=1<<5;
            if(norm&&!sa) cls|=1<<6;
            if(inf&&!sa) cls|=1<<7;
            if(sn) cls|=1<<8;
            if(nan&&!sn) cls|=1<<9;
            res=cls; break; }
    }
    emit(1,op,0,a,b,0,res,flags);
}

/* ---- random helpers ---- */
static uint64_t rng=0x123456789abcdef0ULL;
static uint32_t rnd(void){ rng^=rng<<13; rng^=rng>>7; rng^=rng<<17; return (uint32_t)(rng>>16); }
static int range(int lo,int hi){ return lo+(int)(rnd()%(uint32_t)(hi-lo+1)); }
static uint32_t fp(uint32_t s,int e,uint32_t m){ return (s&1)<<31|(uint32_t)e<<23|(m&0x7FFFFF); }
static int clamp(int e){ return e<0?0:e>254?254:e; }

/* mantissas that hit carries, ties and exact results far more often than uniform ones */
static uint32_t rnd_m(void){
    switch(rnd()%6){
        case 0: return 1u<<(rnd()%23);
        case 1: return 0x7FFFFF&~(1u<<(rnd()%23));
        case 2: return 0x7FFFFF<<(rnd()%24);         /* leading ones */
        case 3: return 0x7FFFFFu>>(rnd()%24);        /* trailing ones, also zero */
        case 4: return (rnd()&0xFFF)<<(rnd()%23);    /* few significant bits */
        default:return rnd();
    }
}
/* random sign, exponent in lo..hi, patterned mantissa (one draw per statement: C leaves argument order open) */
static uint32_t rnd_e(int lo,int hi){
    uint32_t s=rnd(); int e=range(lo,hi); uint32_t m=rnd_m();
    return fp(s,e,m);
}
/* biased random float: mix of full-random and "interesting exponent" values */
static uint32_t rnd_f(void){
    uint32_t s=rnd(), m=(rnd()&1)?rnd_m():rnd();
    switch(rnd()%8){
        case 0: return fp(s,range(0,255),m);         /* any incl inf/nan/sub */
        case 1: return fp(s,range(1,254),m);         /* normal */
        case 2: return fp(s,0,m);                    /* subnormal/zero */
        case 3: return fp(s,range(126,129),m);       /* near 1.0 */
        case 4: return fp(s,range(253,254),m);       /* huge (overflow prone) */
        case 5: return fp(s,range(1,20),m);          /* tiny (underflow prone) */
        case 6: return rnd();                        /* fully random 32-bit */
        default:return fp(s,range(100,139),m);
    }
}

/* ---- constrained-random classes ---- */
/* product near a chosen exponent, addend at a chosen distance from it */
static void rnd_fma(int op,int rm){
    static const int TARGET[]={-30,-1,0,1,2,60,127,200,253,254,255};
    int ep=TARGET[rnd()%11];
    ep+=range(-2,2);
    int ea=range(1,254), eb=clamp(ep+127-ea);
    uint32_t a=rnd_e(ea,ea), b=rnd_e(eb,eb), c=rnd_e(0,0);
    int d=(rnd()&1)?range(-3,3):range(-82,82);       /* 78 is the aligner's far limit */
    vec(op,rm,a,b,op>=FMADD?c|(uint32_t)clamp(ep+d)<<23:0);
}
/* addend is minus the product, rounded and then moved by up to two ulps */
static void rnd_cancel(int op,int rm){
    uint32_t a=rnd_e(60,190), b=rnd_e(60,190);
    uint32_t c=ref_arith(op,RNE,a,b,0).v^0x80000000u;
    if(op==FMSUB||op==FNMADD) c^=0x80000000u;
    vec(op,rm,a,b,c+(uint32_t)range(-2,2));
}
/* products just under the smallest normal number, where underflow depends on the rounding */
static void rnd_min_normal(int op,int rm){
    int ea=range(20,107);
    uint32_t r=rnd();
    vec(op,rm,fp(r,ea,0x7FFFFF-(r>>1&3)),fp(r>>3,127-ea,r>>4&1),op>=FMADD?fp(r>>5,0,(r>>6&3)%3):0);
}
/* sums and differences of close operands, down to the subnormals */
static void rnd_close(int op,int rm){
    uint32_t a=rnd_f(), b;
    int e=clamp((int)((a>>23)&0xFF)+range(-26,26));
    b=rnd_e(e,e);
    if(rnd()&1){ b=a^1u<<(rnd()%4); b^=rnd()<<31; }
    vec(op,rm,a,b,0);
}
/* quotient near a chosen exponent; half the time a multiple of the divisor, give or take an ulp */
static void rnd_div(int rm){
    int eb=range(1,254), eq=(rnd()&1)?range(-26,3):range(-30,260);
    int ea=clamp(eq+eb-127);
    uint32_t a=rnd_e(ea,ea), b=rnd_e(eb,eb);
    if(rnd()&1){
        uint32_t q=0x800|(rnd()&0x7FF), d=0x800|(rnd()&0x7FF), m=q*d;
        while(!(m>>23)) m<<=1;
        a=(a&0xFF800000u)|(m&0x7FFFFF); a+=(uint32_t)range(-1,1);
        b=(b&0xFF800000u)|(d&0x7FF)<<12;
    }
    vec(FDIV,rm,a,b,0);
}
/* perfect squares of up to 12 bits, their neighbours, and patterned mantissas */
static void rnd_sqrt(int rm){
    uint32_t r=0x800|(rnd()&0x7FF);
    float sq=ldexpf((float)(r*r),range(-86,52)*2);
    vec(FSQRT,rm,f2b(sq)+(uint32_t)range(-1,1),0,0);
    vec(FSQRT,rm,((rnd()&3)?rnd_e(1,254):rnd_e(0,0))&0x7FFFFFFF,0,0);
}
/* floats around the integer limits, around n+0.5 and below one; integers with 25+ bits */
static void rnd_cvt(int rm){
    static const uint32_t LIM[]={0x4F000000,0x4F800000,0x4B000000,0x4B800000,0x3F000000,0x3F800000,0x5F800000};
    uint32_t r=rnd(), f=(LIM[r%7]+(uint32_t)range(-3,3))|(r&0x80000000u);
    uint32_t h=f2b((float)(int32_t)(r&0xFFFF)+0.5f)|(r<<1&0x80000000u);
    uint32_t x=rnd_e(120,160), i=1u<<range(24,31);
    i|=1u<<range(0,8); i+=(uint32_t)range(-2,2);
    for(int op=FCVT_W_S;op<=FCVT_WU_S;op++){ vec(op,rm,f,0,0); vec(op,rm,h,0,0); vec(op,rm,x,0,0); }
    for(int op=FCVT_S_W;op<=FCVT_S_WU;op++){ vec(op,rm,i,0,0); vec(op,rm,0u-i,0,0); }
}

int main(int argc,char**argv){
    const char*path = (argc>1)?argv[1]:"fpu_vectors.txt";
    out=fopen(path,"w");
    if(!out){ perror("fopen"); return 1; }

    /* interesting single-precision constants */
    uint32_t K[]= {
        0x00000000,0x80000000,            /* +0 -0 */
        0x3F800000,0xBF800000,            /* +1 -1 */
        0x40000000,0xC0000000,            /* +2 -2 */
        0x3F000000,0x3FC00000,            /* 0.5 1.5 */
        0x7F800000,0xFF800000,            /* +inf -inf */
        0x7FC00000,0x7FBFFFFF,            /* qnan snan(0x7FBFFFFF? -> e=FF m!=0 bit22=0 =>snan) */
        0x7F800001,0xFF800001,            /* snan +/- */
        0x00000001,0x80000001,            /* smallest +/- subnormal */
        0x007FFFFF,0x807FFFFF,            /* largest subnormal +/- */
        0x00800000,0x80800000,            /* smallest normal +/- */
        0x7F7FFFFF,0xFF7FFFFF,            /* largest normal +/- FLT_MAX */
        0x34000000,0x33800000,            /* 2^-23 2^-24 (half-ulp of 1.0) */
        0x4B000000,0x4B7FFFFF,            /* 2^23, ~2^24 (int boundary) */
        0x4F000000,0x4F800000,            /* 2^31, 2^32 */
        0xCF000000,0x4EFFFFFF,            /* -2^31, near 2^31 */
        0x3FFFFFFF,0x3F800001,            /* just below/above 1.0 tie region */
        0x00000002,0x00000003             /* tiny subnormals */
    };
    int NK=sizeof(K)/sizeof(K[0]);
    /* curated subset for the non-RNE modes (bounds the cross-product volume) */
    uint32_t KS[]={0x00000000,0x80000000,0x3F800000,0xBF800000,0x40000000,
                   0x7F800000,0xFF800000,0x7FC00000,0x7F800001,0x00000001,
                   0x007FFFFF,0x00800000,0x7F7FFFFF,0x3F800001,0x4B000000,0x40490FDB};
    int NKS=sizeof(KS)/sizeof(KS[0]);

    /* ---- directed: FMA family. Full NK*NK at RNE; subset KS*KS at other modes ---- */
    for(int op=FADD;op<=FNMADD;op++)
      for(int rm=0;rm<5;rm++){
        if(rm==0){
            for(int i=0;i<NK;i++)for(int j=0;j<NK;j++){
                uint32_t c=(op>=FMADD)?K[(i+j)%NK]:0; vec(op,rm,K[i],K[j],c);
            }
        }else{
            for(int i=0;i<NKS;i++)for(int j=0;j<NKS;j++){
                uint32_t c=(op>=FMADD)?KS[(i+j)%NKS]:0; vec(op,rm,KS[i],KS[j],c);
            }
        }
      }

    /* ---- directed RMM ties on the shared round back-end (FADD, FMUL) ---- */
    /* tie = X + 0.5ulp(X); build via a=X, b=half-ulp(X) for a range of X */
    {
        uint32_t bases[]={0x3F800000,0x40000000,0x40400000,0x41200000,
                          0x3F800001,0x40000001,0x4B000000,0x00800000,
                          0xBF800000,0xC0000000};
        for(int i=0;i<10;i++){
            uint32_t X=bases[i];
            int e=(X>>23)&0xFF;
            if(e<2||e>250) continue;
            uint32_t halfulp = (uint32_t)(e-24)<<23; /* 2^(e-127-24) */
            for(int rm=0;rm<5;rm++){
                vec(FADD,rm,X,halfulp,0);
                vec(FADD,rm,X|0x80000000u,halfulp|0x80000000u,0);
            }
        }
    }

    /* ---- random FMA family ---- */
    for(int op=FADD;op<=FNMADD;op++)
      for(int rm=0;rm<5;rm++)
        for(int n=0;n<110;n++){
            uint32_t a=rnd_f(),b=rnd_f(),c=(op>=FMADD)?rnd_f():0;
            vec(op,rm,a,b,c);
        }

    /* ---- FDIV / FSQRT directed + random (div/sqrt are the slow ops) ---- */
    for(int rm=0;rm<5;rm++){
        for(int i=0;i<NKS;i++)for(int j=0;j<NKS;j++) vec(FDIV,rm,KS[i],KS[j],0);
        for(int i=0;i<NK;i++) vec(FSQRT,rm,K[i],0,0);
        for(int n=0;n<130;n++){ uint32_t a=rnd_f(),b=rnd_f(); vec(FDIV,rm,a,b,0); }
        for(int n=0;n<160;n++){ uint32_t a=rnd_f()&0x7FFFFFFF; vec(FSQRT,rm,a,0,0);}    /* positive */
        for(int n=0;n<24;n++){ vec(FSQRT,rm,rnd_f()|0x80000000u,0,0);}                  /* negative -> NV */
    }

    /* ---- FCVT ---- */
    for(int rm=0;rm<5;rm++){
        for(int i=0;i<NK;i++){ vec(FCVT_W_S,rm,K[i],0,0); vec(FCVT_WU_S,rm,K[i],0,0); }
        for(int i=0;i<NK;i++){ vec(FCVT_S_W,rm,K[i],0,0); vec(FCVT_S_WU,rm,K[i],0,0); }
        uint32_t iv[]={0,1,0x7FFFFFFF,0x80000000u,0xFFFFFFFFu,0x00FFFFFF,0x01000000,
                       0x01000001,0x7F000000,0xFF000000,123456789u,0xDEADBEEFu,2147483647u};
        int NV=sizeof(iv)/sizeof(iv[0]);
        for(int i=0;i<NV;i++){ vec(FCVT_S_W,rm,iv[i],0,0); vec(FCVT_S_WU,rm,iv[i],0,0); }
        for(int n=0;n<150;n++){ uint32_t a=rnd_f(); vec(FCVT_W_S,rm,a,0,0); vec(FCVT_WU_S,rm,a,0,0); }
        for(int n=0;n<150;n++){ uint32_t a=rnd(); vec(FCVT_S_W,rm,a,0,0); vec(FCVT_S_WU,rm,a,0,0); }
    }

    /* ---- special values: every triple of operand classes ---- */
    {
        static const uint32_t C[]={0x00000000,0x80000000,0x3F800000,0xBF800000,INF,INF|0x80000000u,
                                   QNAN,0xFFFFFFFF,0x7F800001,0xFFBFFFFF,0x00000001,0x807FFFFF,0x7F7FFFFF};
        const int NC=sizeof(C)/sizeof(C[0]);
        for(int op=FADD;op<=FNMADD;op++)
          for(int rm=0;rm<5;rm++)
            for(int i=0;i<NC*NC*NC;i++){
                if(op<FMADD&&i>=NC*NC) break;
                if(op>=FMADD&&i%5!=rm&&rm!=RDN) continue; /* RDN is the mode with its own zero sign */
                vec(op,rm,C[i%NC],C[i/NC%NC],op>=FMADD?C[i/NC/NC]:0);
            }
    }

    /* ---- constrained random ---- */
    for(int rm=0;rm<5;rm++)
        for(int n=0;n<NRAND;n++){
            for(int op=FADD;op<=FNMADD;op++)
                if(op!=FDIV&&op!=FSQRT) rnd_fma(op,rm);
            if(n%10==0){
                rnd_min_normal(FMUL,rm);
                for(int op=FMADD;op<=FNMADD;op++) rnd_min_normal(op,rm);
            }
            for(int op=FMADD;op<=FNMADD;op++) rnd_cancel(op,rm);
            rnd_close(FADD,rm); rnd_close(FSUB,rm);
            rnd_div(rm); rnd_div(rm);
            rnd_sqrt(rm);
            rnd_cvt(rm);
        }

    /* ---- fpu_simple: directed + random (combinational, cheap) ---- */
    for(int op=SGNJ;op<=FCLASS;op++){
        for(int i=0;i<NK;i++)for(int j=0;j<NK;j++) emit_simple(op,K[i],K[j]);
        for(int n=0;n<120;n++) { uint32_t a=rnd_f(),b=rnd_f(); emit_simple(op,a,b); }
    }

    fclose(out);
    long total=0; for(int i=0;i<64;i++) total+=counts[i];
    fprintf(stderr,"fpu_vec_gen: wrote %ld vectors to %s\n",total,path);
    fprintf(stderr,"  per-op counts (multi 0..12, simple share codes 0..8):\n");
    const char*nm[]={"FADD/SGNJ","FSUB/SGNJN","FMUL/SGNJX","FDIV/FEQ","FSQRT/FLT",
                     "FMADD/FLE","FMSUB/FMIN","FNMSUB/FMAX","FNMADD/FCLASS",
                     "FCVT_W_S","FCVT_WU_S","FCVT_S_W","FCVT_S_WU"};
    for(int i=0;i<13;i++) fprintf(stderr,"    [%2d] %-14s %ld\n",i,nm[i],counts[i]);
    return 0;
}
