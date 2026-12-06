/* Platform hooks required by spine-c (see spine/extension.h). */
#include <spine/extension.h>
#include <string.h>

/* The atlas page's rendererObject holds a strdup'd texture path; Swift maps it to a Metal texture. */
void _spAtlasPage_createTexture(spAtlasPage *self, const char *path) {
	self->rendererObject = strdup(path);
}

void _spAtlasPage_disposeTexture(spAtlasPage *self) {
	free(self->rendererObject);
	self->rendererObject = NULL;
}

char *_spUtil_readFile(const char *path, int *length) {
	return _spReadFile(path, length);
}
