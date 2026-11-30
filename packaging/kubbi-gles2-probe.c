/*
 * kubbi-gles2-probe — minimal SDL2 + OpenGL ES 2 probe for
 * Sailfish OS (Jolla Phone 2026, Mali-G610 MC2 via libhybris).
 *
 * Purpose: on-device, luanti SIGSEGVs at world join — first glGenTextures()
 * returns 0 ("COpenGLCoreTexture: texture not created"), then the Mali vendor
 * blob calls pthread_mutex_lock(0x3e8) and libhybris' hook dereferences it.
 * This probe reproduces the raw GL stack in a fresh process with
 * env-controlled knobs, so ONE binary can bisect which factor kills the
 * context (window size/fullscreen, GL attributes, vsync, repeated context
 * creation, texture-upload burst, RTT, draw+swap frames) without rebuilding.
 *
 * Build (in luanti.spec): gcc -O2 kubbi-gles2-probe.c $(pkg-config --cflags
 * --libs sdl2) -lGLESv2
 *
 * Feature-detect from shell:  kubbi-gles2-probe --modes   -> prints "PROBE_MODES yes"
 *
 * Env knobs (all optional):
 *   PROBE_LABEL=str     label printed in every line
 *   PROBE_W / PROBE_H   window size in px (default 320x240; ignored if fullscreen)
 *   PROBE_FULLSCREEN=1  SDL_WINDOW_FULLSCREEN at desktop mode; =2 FULLSCREEN_DESKTOP
 *   PROBE_HIDDEN=0      show the window (default: hidden)
 *   PROBE_HIGHDPI=1     add SDL_WINDOW_ALLOW_HIGHDPI (luanti always sets this)
 *   PROBE_RGB=8         SDL_GL_RED/GREEN/BLUE_SIZE (luanti sets 8)
 *   PROBE_ALPHA=0       SDL_GL_ALPHA_SIZE (luanti sets 0 without alpha channel)
 *   PROBE_DEPTH=24      SDL_GL_DEPTH_SIZE (luanti default ZBufferBits=24)
 *   PROBE_STENCIL=0     SDL_GL_STENCIL_SIZE (luanti sets 0: Stencilbuffer=false)
 *   PROBE_VSYNC=1       SDL_GL_SetSwapInterval(1) after MakeCurrent
 *   PROBE_NCTX=N        create+destroy N-1 throwaway windows/contexts before the
 *                       real one (mimics luanti's config fallback loop), default 1
 *   PROBE_NTEX=N        burst: N textures with TEXSIZE x TEXSIZE RGBA upload,
 *                       each checked (name != 0 && glGetError == 0), default 16
 *   PROBE_TEXSIZE=S     texture size for the burst, default 16
 *   PROBE_RTT=1         create color+depth render-to-texture at window size,
 *                       bind FBO, clear, draw, unbind (mimics luanti's lowres RTT)
 *   PROBE_SWAPS=N       frame loop: liveness glGenTextures + clear + draw + swap,
 *                       N frames, default 1
 *
 * Exit code: 0 = all OK, 1 = window/context creation failed or GL errors,
 * 139 = SIGSEGV inside the vendor blob (the luanti crash signature).
 */
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <SDL.h>
#include <SDL_opengles2.h>

static int fails = 0;
static const char *label = "";

static int envi(const char *name, int dflt)
{
	const char *v = getenv(name);
	return (v && *v) ? atoi(v) : dflt;
}

static void check(const char *what, GLenum err, unsigned val)
{
	printf("%s %-22s err=0x%04x val=%-10u %s\n", label, what, err, val,
		err == GL_NO_ERROR ? "OK" : "FAIL");
	if (err != GL_NO_ERROR)
		fails++;
}

/* Liveness probe: a dead Mali context makes glGenTextures return 0 with no GL error. */
static int ctx_alive(const char *where)
{
	GLuint t = 0;
	glGenTextures(1, &t);
	GLenum err = glGetError();
	if (t == 0 || err != GL_NO_ERROR) {
		printf("%s CTXDEAD at %s: glGenTextures val=%u err=0x%04x\n",
			label, where, t, err);
		fails++;
		if (t)
			glDeleteTextures(1, &t);
		return 0;
	}
	glDeleteTextures(1, &t);
	return 1;
}

static SDL_Window *make_window(SDL_GLContext *out_ctx, int w, int h, int fullscreen, int hidden, int highdpi)
{
	Uint32 flags = SDL_WINDOW_OPENGL | SDL_WINDOW_HIDDEN;
	if (fullscreen == 1)
		flags |= SDL_WINDOW_FULLSCREEN;
	else if (fullscreen == 2)
		flags |= SDL_WINDOW_FULLSCREEN_DESKTOP;
	if (!hidden)
		flags &= ~SDL_WINDOW_HIDDEN;
	if (highdpi)
		flags |= SDL_WINDOW_ALLOW_HIGHDPI;

	SDL_Window *win = SDL_CreateWindow("kubbi-probe", SDL_WINDOWPOS_CENTERED,
		SDL_WINDOWPOS_CENTERED, w, h, flags);
	if (!win) {
		printf("%s FAIL CreateWindow(%dx%d fs=%d): %s\n", label, w, h, fullscreen, SDL_GetError());
		return NULL;
	}
	SDL_GLContext ctx = SDL_GL_CreateContext(win);
	if (!ctx) {
		printf("%s FAIL CreateContext: %s\n", label, SDL_GetError());
		SDL_DestroyWindow(win);
		return NULL;
	}
	if (SDL_GL_MakeCurrent(win, ctx) != 0) {
		printf("%s FAIL MakeCurrent: %s\n", label, SDL_GetError());
		SDL_GL_DeleteContext(ctx);
		SDL_DestroyWindow(win);
		return NULL;
	}
	*out_ctx = ctx;
	return win;
}

int main(int argc, char **argv)
{
	if (argc > 1 && strcmp(argv[1], "--modes") == 0) {
		printf("PROBE_MODES yes\n");
		return 0;
	}

	label = getenv("PROBE_LABEL");
	if (!label || !*label)
		label = "probe";

	int W = envi("PROBE_W", 320);
	int H = envi("PROBE_H", 240);
	int fullscreen = envi("PROBE_FULLSCREEN", 0);
	int hidden = envi("PROBE_HIDDEN", 1);
	int highdpi = envi("PROBE_HIGHDPI", 0);
	int rgb = envi("PROBE_RGB", -1);
	int alpha = envi("PROBE_ALPHA", -1);
	int depth = envi("PROBE_DEPTH", -1);
	int stencil = envi("PROBE_STENCIL", -1);
	int vsync = envi("PROBE_VSYNC", -1);
	int nctx = envi("PROBE_NCTX", 1);
	int ntex = envi("PROBE_NTEX", 16);
	int texsize = envi("PROBE_TEXSIZE", 16);
	int rtt = envi("PROBE_RTT", 0);
	int swaps = envi("PROBE_SWAPS", 1);

	if (SDL_Init(SDL_INIT_VIDEO) != 0) {
		printf("%s FAIL SDL_Init: %s\n", label, SDL_GetError());
		return 1;
	}

	if (fullscreen) {
		SDL_DisplayMode dm;
		if (SDL_GetCurrentDisplayMode(0, &dm) == 0) {
			W = dm.w;
			H = dm.h;
		}
	}
	printf("%s mode: win=%dx%d fullscreen=%d hidden=%d highdpi=%d rgb=%d alpha=%d depth=%d stencil=%d vsync=%d nctx=%d ntex=%d texsize=%d rtt=%d swaps=%d\n",
		label, W, H, fullscreen, hidden, highdpi, rgb, alpha, depth, stencil, vsync, nctx, ntex, texsize, rtt, swaps);

	SDL_GL_SetAttribute(SDL_GL_CONTEXT_PROFILE_MASK, SDL_GL_CONTEXT_PROFILE_ES);
	SDL_GL_SetAttribute(SDL_GL_CONTEXT_MAJOR_VERSION, 2);
	SDL_GL_SetAttribute(SDL_GL_CONTEXT_MINOR_VERSION, 0);
	SDL_GL_SetAttribute(SDL_GL_DOUBLEBUFFER, 1);
	if (rgb >= 0) {
		SDL_GL_SetAttribute(SDL_GL_RED_SIZE, rgb);
		SDL_GL_SetAttribute(SDL_GL_GREEN_SIZE, rgb);
		SDL_GL_SetAttribute(SDL_GL_BLUE_SIZE, rgb);
	}
	if (alpha >= 0)
		SDL_GL_SetAttribute(SDL_GL_ALPHA_SIZE, alpha);
	if (depth >= 0)
		SDL_GL_SetAttribute(SDL_GL_DEPTH_SIZE, depth);
	if (stencil >= 0)
		SDL_GL_SetAttribute(SDL_GL_STENCIL_SIZE, stencil);

	/* Mimic luanti's fallback loop: throwaway windows/contexts first. */
	SDL_Window *w = NULL;
	SDL_GLContext ctx = NULL;
	for (int i = 0; i < nctx; i++) {
		SDL_Window *tw;
		SDL_GLContext tc;
		tw = make_window(&tc, W, H, fullscreen, hidden, highdpi);
		if (!tw) {
			if (i == nctx - 1)
				return 1;
			continue;
		}
		if (i < nctx - 1) {
			/* luanti destroys window+context when a config is rejected */
			SDL_GL_MakeCurrent(NULL, NULL);
			SDL_GL_DeleteContext(tc);
			SDL_DestroyWindow(tw);
			printf("%s nctx: throwaway context %d created+destroyed OK\n", label, i + 1);
		} else {
			w = tw;
			ctx = tc;
		}
	}
	if (!w)
		return 1;

	if (vsync >= 0) {
		int r = SDL_GL_SetSwapInterval(vsync);
		printf("%s SDL_GL_SetSwapInterval(%d) = %d (%s)\n", label, vsync, r,
			r == 0 ? "OK" : SDL_GetError());
		if (r != 0)
			fails++;
	}

	int ad = 0, as = 0, aa = 0, ar = 0, ab = 0, ag = 0, abuf = 0;
	SDL_GL_GetAttribute(SDL_GL_DEPTH_SIZE, &ad);
	SDL_GL_GetAttribute(SDL_GL_STENCIL_SIZE, &as);
	SDL_GL_GetAttribute(SDL_GL_ALPHA_SIZE, &aa);
	SDL_GL_GetAttribute(SDL_GL_RED_SIZE, &ar);
	SDL_GL_GetAttribute(SDL_GL_GREEN_SIZE, &ag);
	SDL_GL_GetAttribute(SDL_GL_BLUE_SIZE, &ab);
	SDL_GL_GetAttribute(SDL_GL_BUFFER_SIZE, &abuf);
	printf("%s actual ctx attrs: rgba=%d/%d/%d/%d depth=%d stencil=%d bufsize=%d\n",
		label, ar, ag, ab, aa, ad, as, abuf);

	printf("%s vendor:   %s\n", label, glGetString(GL_VENDOR));
	printf("%s renderer: %s\n", label, glGetString(GL_RENDERER));
	printf("%s version:  %s\n", label, glGetString(GL_VERSION));
	check("glGetString", glGetError(), 0);

	/* --- texture burst (mimics TextureSource::processQueue at world join) --- */
	unsigned char *px = malloc((size_t)texsize * texsize * 4);
	memset(px, 0x7f, (size_t)texsize * texsize * 4);
	int tex_done = 0, tex_firstfail = -1;
	GLenum tex_err = GL_NO_ERROR;
	GLuint *names = malloc(sizeof(GLuint) * (ntex > 0 ? ntex : 1));
	for (int i = 0; i < ntex; i++) {
		GLuint t = 0;
		glGenTextures(1, &t);
		GLenum e = glGetError();
		if (t == 0 || e != GL_NO_ERROR) {
			tex_firstfail = i;
			tex_err = e;
			printf("%s FIRSTFAIL ntex=%d/%d val=%u err=0x%04x\n", label, i, ntex, t, e);
			fails++;
			break;
		}
		names[tex_done++] = t;
		glBindTexture(GL_TEXTURE_2D, t);
		glTexImage2D(GL_TEXTURE_2D, 0, GL_RGBA, texsize, texsize, 0, GL_RGBA,
			GL_UNSIGNED_BYTE, px);
		e = glGetError();
		if (e != GL_NO_ERROR) {
			tex_firstfail = i;
			tex_err = e;
			printf("%s FIRSTFAIL texImage2D i=%d/%d err=0x%04x\n", label, i, ntex, e);
			fails++;
			break;
		}
	}
	printf("%s ntex_done=%d/%d firstfail=%d err=0x%04x\n", label, tex_done, ntex, tex_firstfail, tex_err);
	if (tex_done > 0) {
		check("glGenTextures(burst)", glGetError(), names[0]);
		GLuint b = 0;
		glGenBuffers(1, &b);
		check("glGenBuffers", glGetError(), b);
		glBindBuffer(GL_ARRAY_BUFFER, b);
		glBufferData(GL_ARRAY_BUFFER, 1024, px, GL_STATIC_DRAW);
		check("glBufferData", glGetError(), b);
	}

	/* --- RTT (mimics luanti's lowres_color/lowres_depth render target) --- */
	GLuint rtt_color = 0, rtt_depth_rb = 0, rtt_fbo = 0;
	if (rtt && tex_done > 0) {
		glGenTextures(1, &rtt_color);
		GLenum e = glGetError();
		if (rtt_color == 0 || e != GL_NO_ERROR)
			printf("%s RTT: color texture FAILED val=%u err=0x%04x\n", label, rtt_color, e);
		else {
			glBindTexture(GL_TEXTURE_2D, rtt_color);
			glTexImage2D(GL_TEXTURE_2D, 0, GL_RGBA, W, H, 0, GL_RGBA, GL_UNSIGNED_BYTE, NULL);
			e = glGetError();
			printf("%s RTT color %dx%d err=0x%04x %s\n", label, W, H, e,
				e == GL_NO_ERROR ? "OK" : "FAIL");
			if (e != GL_NO_ERROR)
				fails++;
		}
		glGenRenderbuffers(1, &rtt_depth_rb);
		glBindRenderbuffer(GL_RENDERBUFFER, rtt_depth_rb);
		glRenderbufferStorage(GL_RENDERBUFFER, GL_DEPTH_COMPONENT16, W, H);
		e = glGetError();
		printf("%s RTT depth renderbuffer err=0x%04x %s\n", label, e, e == GL_NO_ERROR ? "OK" : "FAIL");
		if (e != GL_NO_ERROR)
			fails++;
		glGenFramebuffers(1, &rtt_fbo);
		glBindFramebuffer(GL_FRAMEBUFFER, rtt_fbo);
		glFramebufferTexture2D(GL_FRAMEBUFFER, GL_COLOR_ATTACHMENT0, GL_TEXTURE_2D, rtt_color, 0);
		glFramebufferRenderbuffer(GL_FRAMEBUFFER, GL_DEPTH_ATTACHMENT, GL_RENDERBUFFER, rtt_depth_rb);
		GLenum st = glCheckFramebufferStatus(GL_FRAMEBUFFER);
		e = glGetError();
		printf("%s RTT fbo status=0x%04x err=0x%04x %s\n", label, st, e,
			(st == GL_FRAMEBUFFER_COMPLETE && e == GL_NO_ERROR) ? "OK" : "FAIL");
		if (st != GL_FRAMEBUFFER_COMPLETE || e != GL_NO_ERROR)
			fails++;
		if (st == GL_FRAMEBUFFER_COMPLETE) {
			glViewport(0, 0, W, H);
			glClearColor(0.2f, 0.4f, 0.6f, 1.0f);
			glClear(GL_COLOR_BUFFER_BIT | GL_DEPTH_BUFFER_BIT);
			check("RTT clear", glGetError(), 0);
		}
		glBindFramebuffer(GL_FRAMEBUFFER, 0);
	}

	/* --- frame loop with per-frame liveness check + draw + swap --- */
	GLfloat vtx[9] = { 0, 0, 0,  1, 0, 0,  0, 1, 0 };
	GLuint vbo = 0;
	if (swaps > 0 && tex_done > 0) {
		glGenBuffers(1, &vbo);
		glBindBuffer(GL_ARRAY_BUFFER, vbo);
		glBufferData(GL_ARRAY_BUFFER, sizeof vtx, vtx, GL_STATIC_DRAW);
		glVertexAttribPointer(0, 3, GL_FLOAT, GL_FALSE, 0, 0);
		glEnableVertexAttribArray(0);
		glViewport(0, 0, W, H);
		glClearColor(0.2f, 0.4f, 0.6f, 1.0f);
	}
	int frames_done = 0, dead_frame = -1;
	for (int f = 0; f < swaps; f++) {
		if (!ctx_alive("frame-loop")) {
			dead_frame = f;
			break;
		}
		if (tex_done > 0) {
			glClear(GL_COLOR_BUFFER_BIT | GL_DEPTH_BUFFER_BIT);
			GLenum e = glGetError();
			if (e != GL_NO_ERROR) {
				printf("%s FIRSTFAIL clear frame=%d err=0x%04x\n", label, f, e);
				fails++;
				break;
			}
			glDrawArrays(GL_TRIANGLES, 0, 3);
			e = glGetError();
			if (e != GL_NO_ERROR) {
				printf("%s FIRSTFAIL drawArrays frame=%d err=0x%04x\n", label, f, e);
				fails++;
				break;
			}
		}
		SDL_GL_SwapWindow(w);
		frames_done++;
	}
	printf("%s frames_done=%d/%d dead_frame=%d\n", label, frames_done, swaps, dead_frame);
	if (swaps > 0 && tex_done > 0)
		check("swap+draw loop", glGetError(), frames_done);

	/* final liveness */
	ctx_alive("final");

	if (rtt_fbo)
		glDeleteFramebuffers(1, &rtt_fbo);
	if (rtt_color)
		glDeleteTextures(1, &rtt_color);
	if (rtt_depth_rb)
		glDeleteRenderbuffers(1, &rtt_depth_rb);
	if (vbo)
		glDeleteBuffers(1, &vbo);
	if (tex_done > 0)
		glDeleteTextures(tex_done, names);

	SDL_GL_DeleteContext(ctx);
	SDL_DestroyWindow(w);
	SDL_Quit();
	free(px);
	free(names);

	if (fails)
		printf("%s PROBE RESULT FAIL (fails=%d)\n", label, fails);
	else
		printf("%s PROBE RESULT OK\n", label);
	return fails ? 1 : 0;
}
