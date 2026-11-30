/*
 * kubbi-gltrace.so — LD_PRELOAD GL/EGL call tracer for Sailfish OS.
 *
 * Purpose: luanti SIGSEGVs at world join inside the Mali vendor blob
 * (libGLES_mali calls pthread_mutex_lock(0x3e8) -> libhybris hook derefs).
 * The standalone probe can do the same GL calls fine, so we need to know
 * WHICH call in the real luanti process leads into the vendor blob and dies.
 * This shim logs every wrapped GL/EGL call ("->name args" / "<-name") to a
 * file; a signal handler writes "CRASH sig=.. last=<call>". The last "->"
 * line (and the CRASH line) pinpoints the crashing call.
 *
 * IrrlichtMt loads GL procedures via SDL_GL_GetProcAddress (CSDLManager),
 * so this shim also overrides SDL_GL_GetProcAddress/eglGetProcAddress and
 * returns its own wrappers for wrapped names — otherwise the trace would be
 * bypassed for function-pointer calls.
 *
 * Build (in luanti.spec):
 *   gcc -O2 -shared -fPIC -o kubbi-gltrace.so kubbi-gltrace.c -ldl
 * Run:
 *   LD_PRELOAD=/usr/lib64/kubbi-gltrace.so KUBBI_GLTRACE=/tmp/trace.log luanti ...
 * Log path: env KUBBI_GLTRACE (default /tmp/kubbi-gltrace.log).
 */
#define _GNU_SOURCE
#include <dlfcn.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>
#include <signal.h>
#include <fcntl.h>
#include <sys/syscall.h>
#include <GLES2/gl2.h>
#include <SDL.h>

/* EGL ABI types (declared here so we don't depend on EGL/egl.h being in the
 * platform SDK; identical typedefs are legal in C11). */
typedef int EGLint;
typedef unsigned int EGLBoolean;
typedef void *EGLDisplay;
typedef void *EGLConfig;
typedef void *EGLSurface;
typedef void *EGLContext;
typedef void *EGLNativeDisplayType;
typedef void *EGLNativeWindowType;

static int logfd = -1;
static long seq = 0;
static char lastcall[96] = "(start)";

static void setlast(const char *n)
{
	snprintf(lastcall, sizeof lastcall, "%s", n);
}

#define LOG(...) do { \
	char b[600]; \
	int n = snprintf(b, sizeof b, "%ld t%d ", ++seq, (int)syscall(SYS_gettid)); \
	if (n > 0) { \
		int m = snprintf(b + n, sizeof b - n, __VA_ARGS__); \
		if (m > 0 && logfd >= 0) { ssize_t r = write(logfd, b, n + m); (void)r; } \
	} \
} while (0)

static void crash_handler(int sig)
{
	char b[220];
	int n = snprintf(b, sizeof b, "CRASH sig=%d last=%s seq=%ld\n", sig, lastcall, seq);
	if (logfd >= 0) { ssize_t r = write(logfd, b, n); (void)r; }
	signal(sig, SIG_DFL);
	raise(sig);
	_exit(128 + sig);
}

__attribute__((constructor)) static void trace_init(void)
{
	const char *p = getenv("KUBBI_GLTRACE");
	if (!p || !*p)
		p = "/tmp/kubbi-gltrace.log";
	logfd = open(p, O_WRONLY | O_CREAT | O_TRUNC, 0644);
	signal(SIGSEGV, crash_handler);
	signal(SIGABRT, crash_handler);
	signal(SIGBUS, crash_handler);
	LOG("TRACE-START pid=%d preload=%s\n", getpid(), p);
}

__attribute__((destructor)) static void trace_fini(void)
{
	LOG("TRACE-END\n");
	if (logfd >= 0)
		close(logfd);
}

/* ---------- generic wrapper macros (signature-exact) ---------- */

/* void f(void) */
#define WRAP_V0(name) \
	static void (*real_##name)(void); \
	void name(void) { \
		if (!real_##name) real_##name = (void (*)(void))dlsym(RTLD_NEXT, #name); \
		setlast(#name); LOG("->%s\n", #name); \
		real_##name(); \
		LOG("<-%s\n", #name); \
	}

/* void f(t0) */
#define WRAP_V1(name, t0) \
	static void (*real_##name)(t0); \
	void name(t0 a0) { \
		if (!real_##name) real_##name = (void (*)(t0))dlsym(RTLD_NEXT, #name); \
		setlast(#name); LOG("->%s(0x%x)\n", #name, (unsigned)a0); \
		real_##name(a0); \
		LOG("<-%s\n", #name); \
	}

/* void f(t0, t1) */
#define WRAP_V2(name, t0, t1) \
	static void (*real_##name)(t0, t1); \
	void name(t0 a0, t1 a1) { \
		if (!real_##name) real_##name = (void (*)(t0, t1))dlsym(RTLD_NEXT, #name); \
		setlast(#name); LOG("->%s(0x%x,0x%x)\n", #name, (unsigned)a0, (unsigned)a1); \
		real_##name(a0, a1); \
		LOG("<-%s\n", #name); \
	}

/* ret f(void) */
#define WRAP_R0(ret, name) \
	static ret (*real_##name)(void); \
	ret name(void) { \
		if (!real_##name) real_##name = (ret (*)(void))dlsym(RTLD_NEXT, #name); \
		setlast(#name); LOG("->%s\n", #name); \
		ret r = real_##name(); \
		LOG("<-%s\n", #name); \
		return r; \
	}

/* ret f(t0) */
#define WRAP_R1_1(ret, name, t0) \
	static ret (*real_##name)(t0); \
	ret name(t0 a0) { \
		if (!real_##name) real_##name = (ret (*)(t0))dlsym(RTLD_NEXT, #name); \
		setlast(#name); LOG("->%s(0x%x)\n", #name, (unsigned)a0); \
		ret r = real_##name(a0); \
		LOG("<-%s\n", #name); \
		return r; \
	}

/* ---------------- GL wrappers ---------------- */

WRAP_V0(glFlush)
WRAP_V0(glFinish)
WRAP_V1(glEnable, GLenum)
WRAP_V1(glDisable, GLenum)
WRAP_V1(glActiveTexture, GLenum)
WRAP_V1(glGenerateMipmap, GLenum)
WRAP_V1(glUseProgram, GLuint)
WRAP_V1(glCompileShader, GLuint)
WRAP_V1(glLinkProgram, GLuint)
WRAP_V1(glCullFace, GLenum)
WRAP_V1(glFrontFace, GLenum)
WRAP_V1(glDepthMask, GLboolean)
WRAP_V1(glEnableVertexAttribArray, GLuint)
WRAP_V1(glDisableVertexAttribArray, GLuint)
WRAP_V2(glPixelStorei, GLenum, GLint)

static void (*real_glTexParameteri)(GLenum, GLenum, GLint);
void glTexParameteri(GLenum target, GLenum pname, GLint param)
{
	if (!real_glTexParameteri)
		real_glTexParameteri = (void (*)(GLenum, GLenum, GLint))dlsym(RTLD_NEXT, "glTexParameteri");
	setlast("glTexParameteri");
	LOG("->glTexParameteri(0x%x,0x%x,%d)\n", target, pname, param);
	real_glTexParameteri(target, pname, param);
	LOG("<-glTexParameteri\n");
}
WRAP_V2(glBlendFunc, GLenum, GLenum)
WRAP_V1(glDepthFunc, GLenum)
WRAP_V2(glHint, GLenum, GLenum)
WRAP_R1_1(GLuint, glCreateShader, GLenum)
WRAP_R0(GLuint, glCreateProgram)

static GLenum (*real_glGetError)(void);
GLenum glGetError(void)
{
	if (!real_glGetError)
		real_glGetError = (GLenum (*)(void))dlsym(RTLD_NEXT, "glGetError");
	setlast("glGetError");
	GLenum e = real_glGetError();
	if (e != GL_NO_ERROR)
		LOG("glGetError=0x%x\n", e);
	return e;
}

static const GLubyte *(*real_glGetString)(GLenum);
const GLubyte *glGetString(GLenum name)
{
	if (!real_glGetString)
		real_glGetString = (const GLubyte *(*)(GLenum))dlsym(RTLD_NEXT, "glGetString");
	setlast("glGetString");
	const GLubyte *r = real_glGetString(name);
	LOG("<-glGetString(0x%x)=%s\n", name, r ? (const char *)r : "(null)");
	return r;
}

static void (*real_glClear)(GLbitfield);
void glClear(GLbitfield mask)
{
	if (!real_glClear)
		real_glClear = (void (*)(GLbitfield))dlsym(RTLD_NEXT, "glClear");
	setlast("glClear");
	LOG("->glClear mask=0x%x\n", mask);
	real_glClear(mask);
	LOG("<-glClear\n");
}

static void (*real_glViewport)(GLint, GLint, GLsizei, GLsizei);
void glViewport(GLint x, GLint y, GLsizei w, GLsizei h)
{
	if (!real_glViewport)
		real_glViewport = (void (*)(GLint, GLint, GLsizei, GLsizei))dlsym(RTLD_NEXT, "glViewport");
	setlast("glViewport");
	LOG("->glViewport %d,%d %dx%d\n", x, y, w, h);
	real_glViewport(x, y, w, h);
	LOG("<-glViewport\n");
}

static void (*real_glScissor)(GLint, GLint, GLsizei, GLsizei);
void glScissor(GLint x, GLint y, GLsizei w, GLsizei h)
{
	if (!real_glScissor)
		real_glScissor = (void (*)(GLint, GLint, GLsizei, GLsizei))dlsym(RTLD_NEXT, "glScissor");
	setlast("glScissor");
	LOG("->glScissor %d,%d %dx%d\n", x, y, w, h);
	real_glScissor(x, y, w, h);
	LOG("<-glScissor\n");
}

static void (*real_glBindTexture)(GLenum, GLuint);
void glBindTexture(GLenum target, GLuint texture)
{
	if (!real_glBindTexture)
		real_glBindTexture = (void (*)(GLenum, GLuint))dlsym(RTLD_NEXT, "glBindTexture");
	setlast("glBindTexture");
	LOG("->glBindTexture target=0x%x tex=%u\n", target, texture);
	real_glBindTexture(target, texture);
	LOG("<-glBindTexture\n");
}

static void (*real_glBindBuffer)(GLenum, GLuint);
void glBindBuffer(GLenum target, GLuint buffer)
{
	if (!real_glBindBuffer)
		real_glBindBuffer = (void (*)(GLenum, GLuint))dlsym(RTLD_NEXT, "glBindBuffer");
	setlast("glBindBuffer");
	LOG("->glBindBuffer target=0x%x buf=%u\n", target, buffer);
	real_glBindBuffer(target, buffer);
	LOG("<-glBindBuffer\n");
}

static void (*real_glBindFramebuffer)(GLenum, GLuint);
void glBindFramebuffer(GLenum target, GLuint fb)
{
	if (!real_glBindFramebuffer)
		real_glBindFramebuffer = (void (*)(GLenum, GLuint))dlsym(RTLD_NEXT, "glBindFramebuffer");
	setlast("glBindFramebuffer");
	LOG("->glBindFramebuffer target=0x%x fb=%u\n", target, fb);
	real_glBindFramebuffer(target, fb);
	LOG("<-glBindFramebuffer\n");
}

static void (*real_glBindRenderbuffer)(GLenum, GLuint);
void glBindRenderbuffer(GLenum target, GLuint rb)
{
	if (!real_glBindRenderbuffer)
		real_glBindRenderbuffer = (void (*)(GLenum, GLuint))dlsym(RTLD_NEXT, "glBindRenderbuffer");
	setlast("glBindRenderbuffer");
	LOG("->glBindRenderbuffer target=0x%x rb=%u\n", target, rb);
	real_glBindRenderbuffer(target, rb);
	LOG("<-glBindRenderbuffer\n");
}

static void (*real_glGenTextures)(GLsizei, GLuint *);
void glGenTextures(GLsizei n, GLuint *textures)
{
	if (!real_glGenTextures)
		real_glGenTextures = (void (*)(GLsizei, GLuint *))dlsym(RTLD_NEXT, "glGenTextures");
	setlast("glGenTextures");
	LOG("->glGenTextures n=%d\n", n);
	real_glGenTextures(n, textures);
	if (textures && n > 0)
		LOG("<-glGenTextures ids=%u,%u,%u,%u\n",
			textures[0], n > 1 ? textures[1] : 0,
			n > 2 ? textures[2] : 0, n > 3 ? textures[3] : 0);
	else
		LOG("<-glGenTextures\n");
}

static void (*real_glDeleteTextures)(GLsizei, const GLuint *);
void glDeleteTextures(GLsizei n, const GLuint *textures)
{
	if (!real_glDeleteTextures)
		real_glDeleteTextures = (void (*)(GLsizei, const GLuint *))dlsym(RTLD_NEXT, "glDeleteTextures");
	setlast("glDeleteTextures");
	LOG("->glDeleteTextures n=%d first=%u\n", n, (textures && n > 0) ? textures[0] : 0);
	real_glDeleteTextures(n, textures);
	LOG("<-glDeleteTextures\n");
}

static void (*real_glTexImage2D)(GLenum, GLint, GLint, GLsizei, GLsizei, GLint, GLenum, GLenum, const void *);
void glTexImage2D(GLenum target, GLint level, GLint internalformat, GLsizei width, GLsizei height,
	GLint border, GLenum format, GLenum type, const void *pixels)
{
	if (!real_glTexImage2D)
		real_glTexImage2D = (void (*)(GLenum, GLint, GLint, GLsizei, GLsizei, GLint, GLenum, GLenum, const void *))dlsym(RTLD_NEXT, "glTexImage2D");
	setlast("glTexImage2D");
	LOG("->glTexImage2D tgt=0x%x lvl=%d ifmt=0x%x %dx%d fmt=0x%x type=0x%x px=%p\n",
		target, level, internalformat, width, height, format, type, pixels);
	real_glTexImage2D(target, level, internalformat, width, height, border, format, type, pixels);
	LOG("<-glTexImage2D\n");
}

static void (*real_glTexSubImage2D)(GLenum, GLint, GLint, GLint, GLsizei, GLsizei, GLenum, GLenum, const void *);
void glTexSubImage2D(GLenum target, GLint level, GLint xoffset, GLint yoffset, GLsizei width, GLsizei height,
	GLenum format, GLenum type, const void *pixels)
{
	if (!real_glTexSubImage2D)
		real_glTexSubImage2D = (void (*)(GLenum, GLint, GLint, GLint, GLsizei, GLsizei, GLenum, GLenum, const void *))dlsym(RTLD_NEXT, "glTexSubImage2D");
	setlast("glTexSubImage2D");
	LOG("->glTexSubImage2D tgt=0x%x lvl=%d off=%d,%d %dx%d fmt=0x%x px=%p\n",
		target, level, xoffset, yoffset, width, height, format, pixels);
	real_glTexSubImage2D(target, level, xoffset, yoffset, width, height, format, type, pixels);
	LOG("<-glTexSubImage2D\n");
}

static void (*real_glGenBuffers)(GLsizei, GLuint *);
void glGenBuffers(GLsizei n, GLuint *buffers)
{
	if (!real_glGenBuffers)
		real_glGenBuffers = (void (*)(GLsizei, GLuint *))dlsym(RTLD_NEXT, "glGenBuffers");
	setlast("glGenBuffers");
	LOG("->glGenBuffers n=%d\n", n);
	real_glGenBuffers(n, buffers);
	if (buffers && n > 0)
		LOG("<-glGenBuffers ids=%u,%u\n", buffers[0], n > 1 ? buffers[1] : 0);
	else
		LOG("<-glGenBuffers\n");
}

static void (*real_glDeleteBuffers)(GLsizei, const GLuint *);
void glDeleteBuffers(GLsizei n, const GLuint *buffers)
{
	if (!real_glDeleteBuffers)
		real_glDeleteBuffers = (void (*)(GLsizei, const GLuint *))dlsym(RTLD_NEXT, "glDeleteBuffers");
	setlast("glDeleteBuffers");
	LOG("->glDeleteBuffers n=%d\n", n);
	real_glDeleteBuffers(n, buffers);
	LOG("<-glDeleteBuffers\n");
}

static void (*real_glBufferData)(GLenum, GLsizeiptr, const void *, GLenum);
void glBufferData(GLenum target, GLsizeiptr size, const void *data, GLenum usage)
{
	if (!real_glBufferData)
		real_glBufferData = (void (*)(GLenum, GLsizeiptr, const void *, GLenum))dlsym(RTLD_NEXT, "glBufferData");
	setlast("glBufferData");
	LOG("->glBufferData tgt=0x%x size=%ld data=%p usage=0x%x\n", target, (long)size, data, usage);
	real_glBufferData(target, size, data, usage);
	LOG("<-glBufferData\n");
}

static void (*real_glBufferSubData)(GLenum, GLintptr, GLsizeiptr, const void *);
void glBufferSubData(GLenum target, GLintptr offset, GLsizeiptr size, const void *data)
{
	if (!real_glBufferSubData)
		real_glBufferSubData = (void (*)(GLenum, GLintptr, GLsizeiptr, const void *))dlsym(RTLD_NEXT, "glBufferSubData");
	setlast("glBufferSubData");
	LOG("->glBufferSubData tgt=0x%x off=%ld size=%ld\n", target, (long)offset, (long)size);
	real_glBufferSubData(target, offset, size, data);
	LOG("<-glBufferSubData\n");
}

static void (*real_glGenFramebuffers)(GLsizei, GLuint *);
void glGenFramebuffers(GLsizei n, GLuint *fbs)
{
	if (!real_glGenFramebuffers)
		real_glGenFramebuffers = (void (*)(GLsizei, GLuint *))dlsym(RTLD_NEXT, "glGenFramebuffers");
	setlast("glGenFramebuffers");
	LOG("->glGenFramebuffers n=%d\n", n);
	real_glGenFramebuffers(n, fbs);
	if (fbs && n > 0)
		LOG("<-glGenFramebuffers id=%u\n", fbs[0]);
	else
		LOG("<-glGenFramebuffers\n");
}

static void (*real_glDeleteFramebuffers)(GLsizei, const GLuint *);
void glDeleteFramebuffers(GLsizei n, const GLuint *fbs)
{
	if (!real_glDeleteFramebuffers)
		real_glDeleteFramebuffers = (void (*)(GLsizei, const GLuint *))dlsym(RTLD_NEXT, "glDeleteFramebuffers");
	setlast("glDeleteFramebuffers");
	LOG("->glDeleteFramebuffers n=%d\n", n);
	real_glDeleteFramebuffers(n, fbs);
	LOG("<-glDeleteFramebuffers\n");
}

static void (*real_glGenRenderbuffers)(GLsizei, GLuint *);
void glGenRenderbuffers(GLsizei n, GLuint *rbs)
{
	if (!real_glGenRenderbuffers)
		real_glGenRenderbuffers = (void (*)(GLsizei, GLuint *))dlsym(RTLD_NEXT, "glGenRenderbuffers");
	setlast("glGenRenderbuffers");
	LOG("->glGenRenderbuffers n=%d\n", n);
	real_glGenRenderbuffers(n, rbs);
	if (rbs && n > 0)
		LOG("<-glGenRenderbuffers id=%u\n", rbs[0]);
	else
		LOG("<-glGenRenderbuffers\n");
}

static void (*real_glFramebufferTexture2D)(GLenum, GLenum, GLenum, GLuint, GLint);
void glFramebufferTexture2D(GLenum target, GLenum attachment, GLenum textarget, GLuint texture, GLint level)
{
	if (!real_glFramebufferTexture2D)
		real_glFramebufferTexture2D = (void (*)(GLenum, GLenum, GLenum, GLuint, GLint))dlsym(RTLD_NEXT, "glFramebufferTexture2D");
	setlast("glFramebufferTexture2D");
	LOG("->glFramebufferTexture2D tgt=0x%x att=0x%x tex=%u lvl=%d\n", target, attachment, texture, level);
	real_glFramebufferTexture2D(target, attachment, textarget, texture, level);
	LOG("<-glFramebufferTexture2D\n");
}

static void (*real_glFramebufferRenderbuffer)(GLenum, GLenum, GLenum, GLuint);
void glFramebufferRenderbuffer(GLenum target, GLenum attachment, GLenum rbtarget, GLuint rb)
{
	if (!real_glFramebufferRenderbuffer)
		real_glFramebufferRenderbuffer = (void (*)(GLenum, GLenum, GLenum, GLuint))dlsym(RTLD_NEXT, "glFramebufferRenderbuffer");
	setlast("glFramebufferRenderbuffer");
	LOG("->glFramebufferRenderbuffer tgt=0x%x att=0x%x rb=%u\n", target, attachment, rb);
	real_glFramebufferRenderbuffer(target, attachment, rbtarget, rb);
	LOG("<-glFramebufferRenderbuffer\n");
}

static GLenum (*real_glCheckFramebufferStatus)(GLenum);
GLenum glCheckFramebufferStatus(GLenum target)
{
	if (!real_glCheckFramebufferStatus)
		real_glCheckFramebufferStatus = (GLenum (*)(GLenum))dlsym(RTLD_NEXT, "glCheckFramebufferStatus");
	setlast("glCheckFramebufferStatus");
	GLenum r = real_glCheckFramebufferStatus(target);
	LOG("<-glCheckFramebufferStatus(0x%x)=0x%x\n", target, r);
	return r;
}

static void (*real_glRenderbufferStorage)(GLenum, GLenum, GLsizei, GLsizei);
void glRenderbufferStorage(GLenum target, GLenum internalformat, GLsizei width, GLsizei height)
{
	if (!real_glRenderbufferStorage)
		real_glRenderbufferStorage = (void (*)(GLenum, GLenum, GLsizei, GLsizei))dlsym(RTLD_NEXT, "glRenderbufferStorage");
	setlast("glRenderbufferStorage");
	LOG("->glRenderbufferStorage fmt=0x%x %dx%d\n", internalformat, width, height);
	real_glRenderbufferStorage(target, internalformat, width, height);
	LOG("<-glRenderbufferStorage\n");
}

static void (*real_glDrawArrays)(GLenum, GLint, GLsizei);
void glDrawArrays(GLenum mode, GLint first, GLsizei count)
{
	if (!real_glDrawArrays)
		real_glDrawArrays = (void (*)(GLenum, GLint, GLsizei))dlsym(RTLD_NEXT, "glDrawArrays");
	setlast("glDrawArrays");
	LOG("->glDrawArrays mode=0x%x first=%d count=%d\n", mode, first, count);
	real_glDrawArrays(mode, first, count);
	LOG("<-glDrawArrays\n");
}

static void (*real_glDrawElements)(GLenum, GLsizei, GLenum, const void *);
void glDrawElements(GLenum mode, GLsizei count, GLenum type, const void *indices)
{
	if (!real_glDrawElements)
		real_glDrawElements = (void (*)(GLenum, GLsizei, GLenum, const void *))dlsym(RTLD_NEXT, "glDrawElements");
	setlast("glDrawElements");
	LOG("->glDrawElements mode=0x%x count=%d type=0x%x idx=%p\n", mode, count, type, indices);
	real_glDrawElements(mode, count, type, indices);
	LOG("<-glDrawElements\n");
}

static void (*real_glVertexAttribPointer)(GLuint, GLint, GLenum, GLboolean, GLsizei, const void *);
void glVertexAttribPointer(GLuint index, GLint size, GLenum type, GLboolean normalized, GLsizei stride, const void *pointer)
{
	if (!real_glVertexAttribPointer)
		real_glVertexAttribPointer = (void (*)(GLuint, GLint, GLenum, GLboolean, GLsizei, const void *))dlsym(RTLD_NEXT, "glVertexAttribPointer");
	setlast("glVertexAttribPointer");
	LOG("->glVertexAttribPointer idx=%u size=%d\n", index, size);
	real_glVertexAttribPointer(index, size, type, normalized, stride, pointer);
	LOG("<-glVertexAttribPointer\n");
}

/* ---------------- EGL wrappers ---------------- */

static EGLBoolean (*real_eglSwapBuffers)(EGLDisplay, EGLSurface);
EGLBoolean eglSwapBuffers(EGLDisplay dpy, EGLSurface surf)
{
	if (!real_eglSwapBuffers)
		real_eglSwapBuffers = (EGLBoolean (*)(EGLDisplay, EGLSurface))dlsym(RTLD_NEXT, "eglSwapBuffers");
	setlast("eglSwapBuffers");
	LOG("->eglSwapBuffers dpy=%p surf=%p\n", dpy, surf);
	EGLBoolean r = real_eglSwapBuffers(dpy, surf);
	LOG("<-eglSwapBuffers=%d\n", r);
	return r;
}

static EGLBoolean (*real_eglMakeCurrent)(EGLDisplay, EGLSurface, EGLSurface, EGLContext);
EGLBoolean eglMakeCurrent(EGLDisplay dpy, EGLSurface draw, EGLSurface read, EGLContext ctx)
{
	if (!real_eglMakeCurrent)
		real_eglMakeCurrent = (EGLBoolean (*)(EGLDisplay, EGLSurface, EGLSurface, EGLContext))dlsym(RTLD_NEXT, "eglMakeCurrent");
	setlast("eglMakeCurrent");
	LOG("->eglMakeCurrent dpy=%p ctx=%p\n", dpy, ctx);
	EGLBoolean r = real_eglMakeCurrent(dpy, draw, read, ctx);
	LOG("<-eglMakeCurrent=%d\n", r);
	return r;
}

static EGLContext (*real_eglCreateContext)(EGLDisplay, EGLConfig, EGLContext, const EGLint *);
EGLContext eglCreateContext(EGLDisplay dpy, EGLConfig config, EGLContext share, const EGLint *attribs)
{
	if (!real_eglCreateContext)
		real_eglCreateContext = (EGLContext (*)(EGLDisplay, EGLConfig, EGLContext, const EGLint *))dlsym(RTLD_NEXT, "eglCreateContext");
	setlast("eglCreateContext");
	LOG("->eglCreateContext dpy=%p attribs=%s\n", dpy, attribs ? "set" : "null");
	EGLContext r = real_eglCreateContext(dpy, config, share, attribs);
	LOG("<-eglCreateContext=%p\n", r);
	return r;
}

static EGLSurface (*real_eglCreateWindowSurface)(EGLDisplay, EGLConfig, EGLNativeWindowType, const EGLint *);
EGLSurface eglCreateWindowSurface(EGLDisplay dpy, EGLConfig config, EGLNativeWindowType win, const EGLint *attribs)
{
	if (!real_eglCreateWindowSurface)
		real_eglCreateWindowSurface = (EGLSurface (*)(EGLDisplay, EGLConfig, EGLNativeWindowType, const EGLint *))dlsym(RTLD_NEXT, "eglCreateWindowSurface");
	setlast("eglCreateWindowSurface");
	LOG("->eglCreateWindowSurface dpy=%p win=%p\n", dpy, win);
	EGLSurface r = real_eglCreateWindowSurface(dpy, config, win, attribs);
	LOG("<-eglCreateWindowSurface=%p\n", r);
	return r;
}

static EGLBoolean (*real_eglDestroyContext)(EGLDisplay, EGLContext);
EGLBoolean eglDestroyContext(EGLDisplay dpy, EGLContext ctx)
{
	if (!real_eglDestroyContext)
		real_eglDestroyContext = (EGLBoolean (*)(EGLDisplay, EGLContext))dlsym(RTLD_NEXT, "eglDestroyContext");
	setlast("eglDestroyContext");
	LOG("->eglDestroyContext ctx=%p\n", ctx);
	EGLBoolean r = real_eglDestroyContext(dpy, ctx);
	LOG("<-eglDestroyContext=%d\n", r);
	return r;
}

static EGLBoolean (*real_eglSwapInterval)(EGLDisplay, EGLint);
EGLBoolean eglSwapInterval(EGLDisplay dpy, EGLint interval)
{
	if (!real_eglSwapInterval)
		real_eglSwapInterval = (EGLBoolean (*)(EGLDisplay, EGLint))dlsym(RTLD_NEXT, "eglSwapInterval");
	setlast("eglSwapInterval");
	LOG("->eglSwapInterval interval=%d\n", interval);
	EGLBoolean r = real_eglSwapInterval(dpy, interval);
	LOG("<-eglSwapInterval=%d\n", r);
	return r;
}

static EGLint (*real_eglGetError)(void);
EGLint eglGetError(void)
{
	if (!real_eglGetError)
		real_eglGetError = (EGLint (*)(void))dlsym(RTLD_NEXT, "eglGetError");
	setlast("eglGetError");
	EGLint e = real_eglGetError();
	if (e != 0x3000) /* EGL_SUCCESS */
		LOG("eglGetError=0x%x\n", e);
	return e;
}

static EGLContext (*real_eglGetCurrentContext)(void);
EGLContext eglGetCurrentContext(void)
{
	if (!real_eglGetCurrentContext)
		real_eglGetCurrentContext = (EGLContext (*)(void))dlsym(RTLD_NEXT, "eglGetCurrentContext");
	return real_eglGetCurrentContext();
}

/* ---------------- GetProcAddress overrides ---------------- */

typedef void *(*vfp)(void);
static const struct { const char *name; vfp fn; } wtab[] = {
	{ "glGetError", (vfp)glGetError },
	{ "glGetString", (vfp)glGetString },
	{ "glFlush", (vfp)glFlush },
	{ "glFinish", (vfp)glFinish },
	{ "glEnable", (vfp)glEnable },
	{ "glDisable", (vfp)glDisable },
	{ "glActiveTexture", (vfp)glActiveTexture },
	{ "glGenerateMipmap", (vfp)glGenerateMipmap },
	{ "glUseProgram", (vfp)glUseProgram },
	{ "glCompileShader", (vfp)glCompileShader },
	{ "glLinkProgram", (vfp)glLinkProgram },
	{ "glCullFace", (vfp)glCullFace },
	{ "glFrontFace", (vfp)glFrontFace },
	{ "glDepthMask", (vfp)glDepthMask },
	{ "glEnableVertexAttribArray", (vfp)glEnableVertexAttribArray },
	{ "glDisableVertexAttribArray", (vfp)glDisableVertexAttribArray },
	{ "glTexParameteri", (vfp)glTexParameteri },
	{ "glPixelStorei", (vfp)glPixelStorei },
	{ "glBlendFunc", (vfp)glBlendFunc },
	{ "glDepthFunc", (vfp)glDepthFunc },
	{ "glHint", (vfp)glHint },
	{ "glCreateShader", (vfp)glCreateShader },
	{ "glCreateProgram", (vfp)glCreateProgram },
	{ "glClear", (vfp)glClear },
	{ "glViewport", (vfp)glViewport },
	{ "glScissor", (vfp)glScissor },
	{ "glBindTexture", (vfp)glBindTexture },
	{ "glBindBuffer", (vfp)glBindBuffer },
	{ "glBindFramebuffer", (vfp)glBindFramebuffer },
	{ "glBindRenderbuffer", (vfp)glBindRenderbuffer },
	{ "glGenTextures", (vfp)glGenTextures },
	{ "glDeleteTextures", (vfp)glDeleteTextures },
	{ "glTexImage2D", (vfp)glTexImage2D },
	{ "glTexSubImage2D", (vfp)glTexSubImage2D },
	{ "glGenBuffers", (vfp)glGenBuffers },
	{ "glDeleteBuffers", (vfp)glDeleteBuffers },
	{ "glBufferData", (vfp)glBufferData },
	{ "glBufferSubData", (vfp)glBufferSubData },
	{ "glGenFramebuffers", (vfp)glGenFramebuffers },
	{ "glDeleteFramebuffers", (vfp)glDeleteFramebuffers },
	{ "glGenRenderbuffers", (vfp)glGenRenderbuffers },
	{ "glFramebufferTexture2D", (vfp)glFramebufferTexture2D },
	{ "glFramebufferRenderbuffer", (vfp)glFramebufferRenderbuffer },
	{ "glCheckFramebufferStatus", (vfp)glCheckFramebufferStatus },
	{ "glRenderbufferStorage", (vfp)glRenderbufferStorage },
	{ "glDrawArrays", (vfp)glDrawArrays },
	{ "glDrawElements", (vfp)glDrawElements },
	{ "glVertexAttribPointer", (vfp)glVertexAttribPointer },
	{ "eglSwapBuffers", (vfp)eglSwapBuffers },
	{ "eglMakeCurrent", (vfp)eglMakeCurrent },
	{ "eglCreateContext", (vfp)eglCreateContext },
	{ "eglCreateWindowSurface", (vfp)eglCreateWindowSurface },
	{ "eglDestroyContext", (vfp)eglDestroyContext },
	{ "eglSwapInterval", (vfp)eglSwapInterval },
	{ "eglGetError", (vfp)eglGetError },
};

static void *find_wrap(const char *name)
{
	for (size_t i = 0; i < sizeof wtab / sizeof wtab[0]; i++)
		if (!strcmp(wtab[i].name, name))
			return (void *)wtab[i].fn;
	return NULL;
}

static void *(*real_SDL_GL_GetProcAddress)(const char *);
void *SDL_GL_GetProcAddress(const char *proc)
{
	if (!real_SDL_GL_GetProcAddress)
		real_SDL_GL_GetProcAddress = (void *(*)(const char *))dlsym(RTLD_NEXT, "SDL_GL_GetProcAddress");
	void *w = find_wrap(proc);
	if (w) {
		LOG("SDL_GL_GetProcAddress(%s)=SHIM\n", proc);
		return w;
	}
	return real_SDL_GL_GetProcAddress(proc);
}

static void *(*real_eglGetProcAddress)(const char *);
void *eglGetProcAddress(const char *proc)
{
	if (!real_eglGetProcAddress)
		real_eglGetProcAddress = (void *(*)(const char *))dlsym(RTLD_NEXT, "eglGetProcAddress");
	void *w = find_wrap(proc);
	if (w)
		return w;
	return real_eglGetProcAddress(proc);
}
