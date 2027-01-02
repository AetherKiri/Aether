"""Connect the 6.99 script engine to the 7.8 native Python 2 renderer."""
import renpy
import pygame_sdl2 as pygame


class Draw(object):
    def __init__(self, *args):
        from renpy.gl.gldraw import GLDraw
        self.backend = GLDraw("gles" if renpy.ios else "gl")

    def __getattr__(self, name):
        return getattr(self.backend, name)

    def set_mode(self, virtual_size, physical_size, fullscreen):
        return self.backend.init(virtual_size)

    def deinit(self):
        self.backend.quit()

    def update_mouse(self):
        self.backend.update()

    def draw_screen(self, tree, fullscreen_video=False):
        self.backend.draw_screen(tree)

    def screenshot(self, tree, fullscreen_video=False):
        return self.backend.screenshot(tree)


def get_renders(cache):
    with cache.lock:
        return [ce.texture for ce in cache.cache.values()
                if isinstance(getattr(ce, "texture", None), renpy.display.render.Render)]


def install():
    import renpy.display.accelerator
    import renpy.gl.gldraw
    import sys
    # RenPy 6 restores its module snapshot before re-opening. Cython imports
    # the GL helpers lazily, so restore their package attributes as well.
    for name in ("glfunctions", "gltexture", "gldraw", "glenviron_shader", "glrtt_copy", "glrtt_fbo"):
        if "renpy.gl." + name in sys.modules:
            setattr(renpy.gl, name, sys.modules["renpy.gl." + name])
    renpy.emscripten = False
    renpy.config.gl_set_attributes = None
    renpy.config.log_gl_extensions = False
    renpy.display.im.Cache.get_renders = get_renders
    renpy.display.core.get_size = pygame.display.get_size
    renpy.display.get_info = pygame.display.Info
    renpy.display.core.Interface.before_resize = renpy.display.core.Interface.kill_textures_and_surfaces
    renpy.display.core.Displayable._offer_size = None
    renpy.plog = lambda *args: None
    renpy.display.core.absolute.compute_raw = staticmethod(
        lambda value, size: value * size if type(value) is float else value)
    renpy.config.ftfont_scale = {}
    renpy.config.ftfont_vertical_extent_scale = {}
    renpy.preferences.Preferences.font_size = 1.0
    renpy.preferences.Preferences.font_line_spacing = 1.0
    renpy.display.layout.check_modal = lambda modal, *_: bool(modal)
