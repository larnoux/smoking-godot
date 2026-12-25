/* SPDX-License-Identifier: GPL-2.0-or-later */
/* One request per child: little-endian slot and length, AVIF in, packed RGB8 out. */
#ifndef _WIN32
#define _POSIX_C_SOURCE 200809L
#endif
#include <avif/avif.h>
#include <stdio.h>
#include <stdlib.h>
#include <stdint.h>
#ifdef _WIN32
#include <io.h>
#include <fcntl.h>
#include <windows.h>
#else
#include <signal.h>
#include <unistd.h>
#endif

static const unsigned sizes[][2] = {
    {4608,2592},{4608,2592},{7680,4320},{2560,432},{2560,432},{2560,432},
    {2016,2016},{2376,3744},{1560,2376},{1728,1800},{1632,1008},{416,624},
    {5120,2880},{5120,2880},{5120,2880},{5120,2880},{3840,2160}
};

#ifdef _WIN32
static DWORD WINAPI deadline(void *unused) {
    (void)unused;
    Sleep(15000);
    TerminateProcess(GetCurrentProcess(), 5);
    return 0;
}
#else
static void deadline(int signum) {
    (void)signum;
    _Exit(5);
}
#endif

static int convert(const uint8_t *src, size_t len, unsigned w, unsigned h, uint8_t *dst) {
    avifDecoder *d = avifDecoderCreate();
    if (!d) return 0;
    d->maxThreads = 4;
    d->imageSizeLimit = w*h;
    d->imageDimensionLimit = w>h ? w : h;
    d->imageCountLimit = 1;
    d->ignoreExif = d->ignoreXMP = AVIF_TRUE;
    int ok = avifDecoderSetIOMemory(d,src,len)==AVIF_RESULT_OK &&
        avifDecoderParse(d)==AVIF_RESULT_OK && d->imageCount==1 &&
        d->image->width==w && d->image->height==h && d->image->depth==8 &&
        !d->alphaPresent && avifDecoderNextImage(d)==AVIF_RESULT_OK;
    if (ok) {
        avifRGBImage rgb;
        avifRGBImageSetDefaults(&rgb,d->image);
        rgb.format = AVIF_RGB_FORMAT_RGB;
        rgb.pixels = dst;
        rgb.rowBytes = w*3;
        rgb.maxThreads = 4;
        ok = avifImageYUVToRGB(d->image,&rgb)==AVIF_RESULT_OK;
    }
    avifDecoderDestroy(d);
    return ok;
}

int main(void) {
#ifdef _WIN32
    HANDLE watchdog = CreateThread(NULL,0,deadline,NULL,0,NULL);
    if (!watchdog) return 1;
    CloseHandle(watchdog);
    if (_setmode(_fileno(stdin),_O_BINARY)<0 || _setmode(_fileno(stdout),_O_BINARY)<0) return 1;
#else
    struct sigaction watchdog = {0};
    watchdog.sa_handler = deadline;
    sigset_t alarm_set;
    if (sigemptyset(&watchdog.sa_mask)<0 || sigemptyset(&alarm_set)<0 ||
        sigaddset(&alarm_set,SIGALRM)<0 || sigaction(SIGALRM,&watchdog,NULL)<0 ||
        sigprocmask(SIG_UNBLOCK,&alarm_set,NULL)<0) return 1;
    alarm(15);
#endif
    uint32_t header[2];
    if (fread(header,sizeof header,1,stdin)!=1 ||
        header[0]>=sizeof sizes/sizeof sizes[0] || !header[1] || header[1]>4194304) return 2;
    const unsigned *dim = sizes[header[0]];
    size_t count = (size_t)dim[0]*dim[1]*3;
    uint8_t *src = malloc(header[1]), *dst = malloc(count);
    int ok = src && dst && fread(src,1,header[1],stdin)==header[1] &&
        convert(src,header[1],dim[0],dim[1],dst);
    free(src);
    if (ok) ok = fwrite(dst,1,count,stdout)==count && fflush(stdout)==0;
    free(dst);
    return ok ? 0 : 3;
}
