/*
 * kubbi-gles2-probe — minimal SDL2 + OpenGL ES 2 smoke test for
 * Sailfish OS (Jolla Phone 2026, Mali-G610 via libhybris).
 *
 * Purpose: answer whether the raw GLES2 stack on the phone can create GL
 * objects at all, independent of Luanti. On-device, luanti at world join
 * gets glGenTextures() == 0 ("texture not created") and the Mali vendor
 * blob later SIGSEGVs; this probe runs the same core calls in a fresh
 * context and prints one line per call.
 *
 * Build (in luanti.spec): gcc -O2 kubbi-gles2-probe.c $(pkg-config --cflags
 * --libs sdl2) -lGLESv2
 *
 * Run:  SDL_VIDEODRIVER=wayland kubbi-gles2-probe
 * Exit code 0 only if every checked call returned GL_NO_ERROR.
 */
#include <stdio.h>
#include <string.h>
#include <SDL.h>
#include <SDL_opengles2.h>

static int fails = 0;

static void check(const char *what, GLenum err, unsigned val)
{
	printf("%-24s err=0x%04x val=%-10u %s\n", what, err, val,
		err == GL_NO_ERROR ? "OK" : "FAIL");
	if (err != GL_NO_ERROR)
		fails++;
}

int main(void)
{
	if (SDL_Init(SDL_INIT_VIDEO) != 0) {
		printf("FAIL SDL_Init: %s\n", SDL_GetError());
		return 1;
	}
	SDL_GL_SetAttribute(SDL_GL_CONTEXT_PROFILE_MASK, SDL_GL_CONTEXT_PROFILE_ES);
	SDL_GL_SetAttribute(SDL_GL_CONTEXT_MAJOR_VERSION, 2);
	SDL_GL_SetAttribute(SDL_GL_CONTEXT_MINOR_VERSION, 0);
	SDL_GL_SetAttribute(SDL_GL_DOUBLEBUFFER, 1);

	SDL_Window *w = SDL_CreateWindow("kubbi-probe", 0, 0, 320, 240,
		SDL_WINDOW_OPENGL | SDL_WINDOW_HIDDEN);
	if (!w) {
		printf("FAIL CreateWindow: %s\n", SDL_GetError());
		return 1;
	}
	SDL_GLContext ctx = SDL_GL_CreateContext(w);
	if (!ctx) {
		printf("FAIL CreateContext: %s\n", SDL_GetError());
		return 1;
	}
	if (SDL_GL_MakeCurrent(w, ctx) != 0) {
		printf("FAIL MakeCurrent: %s\n", SDL_GetError());
		return 1;
	}

	printf("vendor:   %s\n", glGetString(GL_VENDOR));
	printf("renderer: %s\n", glGetString(GL_RENDERER));
	printf("version:  %s\n", glGetString(GL_VERSION));
	check("glGetString", glGetError(), 0);

	GLuint tex[16] = {0}, buf[16] = {0}, fb = 0;
	glGenTextures(16, tex);
	check("glGenTextures", glGetError(), tex[0]);
	glGenBuffers(16, buf);
	check("glGenBuffers", glGetError(), buf[0]);
	glGenFramebuffers(1, &fb);
	check("glGenFramebuffers", glGetError(), fb);

	unsigned char px[16 * 16 * 4];
	memset(px, 0x7f, sizeof px);
	glBindTexture(GL_TEXTURE_2D, tex[0]);
	glTexImage2D(GL_TEXTURE_2D, 0, GL_RGBA, 16, 16, 0, GL_RGBA,
		GL_UNSIGNED_BYTE, px);
	check("glTexImage2D", glGetError(), tex[0]);

	glBindBuffer(GL_ARRAY_BUFFER, buf[0]);
	glBufferData(GL_ARRAY_BUFFER, 1024, px, GL_STATIC_DRAW);
	check("glBufferData", glGetError(), buf[0]);

	glBindFramebuffer(GL_FRAMEBUFFER, fb);
	glFramebufferTexture2D(GL_FRAMEBUFFER, GL_COLOR_ATTACHMENT0,
		GL_TEXTURE_2D, tex[0], 0);
	check("glFramebufferTexture2D", glGetError(),
		glCheckFramebufferStatus(GL_FRAMEBUFFER));
	glBindFramebuffer(GL_FRAMEBUFFER, 0);

	glViewport(0, 0, 320, 240);
	glClearColor(0.2f, 0.4f, 0.6f, 1.0f);
	glClear(GL_COLOR_BUFFER_BIT);
	check("glClear", glGetError(), 0);

	GLfloat vtx[9] = { 0, 0, 0,  1, 0, 0,  0, 1, 0 };
	glBindBuffer(GL_ARRAY_BUFFER, buf[0]);
	glBufferData(GL_ARRAY_BUFFER, sizeof vtx, vtx, GL_STATIC_DRAW);
	glVertexAttribPointer(0, 3, GL_FLOAT, GL_FALSE, 0, 0);
	glEnableVertexAttribArray(0);
	glDrawArrays(GL_TRIANGLES, 0, 3);
	check("glDrawArrays", glGetError(), 0);

	SDL_GL_SwapWindow(w);
	const char *serr = SDL_GetError();
	printf("SDL_GL_SwapWindow: %s\n", serr[0] ? serr : "OK");

	if (fails)
		printf("PROBE FAIL (%d calls failed)\n", fails);
	else
		printf("PROBE OK\n");
	return fails ? 1 : 0;
}
