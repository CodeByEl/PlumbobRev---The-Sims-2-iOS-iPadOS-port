/* HUD-aware framing for native Live camera moves. The shared SG projection is
 * translated, so drawing, native projection and picking use the same frustum.
 * The per-camera activation survives player hand-back; controller poses and
 * tracking differences are untouched. */
#include "host.h"
#include "sims2_settings.h"
#include <math.h>
#include <stdlib.h>
#include <string.h>

float s2_camera_hud_shift(float y, float visible);
void s2_camera_shift_projection(float matrix[16], float shift);
float s2_camera_hud_visible(float visible,float width,float right);

static float cf(uint32_t p) { float f; uint32_t b=MEM32(p); memcpy(&f,&b,4); return f; }
static uint32_t cg(uint32_t p,unsigned off)
{
    if (!p || !void_vm_readable(p,4)) return 0;
    uint32_t vt=MEM32(p);
    if (!vt || !void_vm_readable(vt+off,4)) return 0;
    uint32_t fn=MEM32(vt+off);
    return void_dispatch_find(fn)?void_call_guest_this(fn,p,0,NULL):0;
}
struct framing { uint32_t camera; int active; };
static struct framing frames[16];
static struct framing *framing(uint32_t camera)
{
    for (unsigned i=0;i<16;++i) if (frames[i].camera==camera) return frames+i;
    for (unsigned i=0;i<16;++i) if (!frames[i].camera) {
        frames[i]=(struct framing){camera,0}; return frames+i;
    }
    unsigned i=(camera>>4)%16; frames[i]=(struct framing){camera,0}; return frames+i;
}
void s2_camera_hud_reset(uint32_t camera)
{
    for (unsigned i=0;i<16;++i)
        if (frames[i].camera==camera) frames[i]=(struct framing){0,0};
}
static void (*target_original[2])(void);
static void target(unsigned cs)
{
    uint32_t camera=g_ecx, from=g_cur_func;
    int automatic=cs ? (from==0x00CD6810u || from==0x00CD8300u || from==0x00CD6F20u ||
                        from==0x0052F0BEu || from==0x0052F225u) :
                       (from==0xA0B4A760u || from==0xA0B48110u ||
                        from==0xA061B1D5u || from==0xA061B36Cu);
    if (automatic && void_vm_readable(camera,4) &&
        MEM32(camera)==(cs?0x011F7418u:0xA0DBA6FCu)) framing(camera)->active=1;
    target_original[cs]();
}
static void target_cs(void) { target(1); }
static void target_base(void) { target(0); }
static void install(void)
{
    static int done;
    if (done) return; done=1;
    target_original[0]=void_dispatch_find(0xA0359AC0u);
    target_original[1]=void_dispatch_find(0x009DEEA0u);
    if (target_original[0]) void_dispatch_add(0xA0359AC0u,target_base);
    if (target_original[1]) void_dispatch_add(0x009DEEA0u,target_cs);
}
static int visible(uint32_t w,int cs,uint32_t manager)
{
    if (!w || !void_vm_readable(w,0xEC) || MEM32(w+4)!=manager) return 0;
    uint32_t f=MEM32(w+(cs?0xD8:0xE8));
    return (f&1) && !(f&0x200000u);
}
/* Both GZ window ABIs store the GLOBAL logical rectangle at +24..+30.
 * Descend only visible ancestors, restricting painted bottom panels to those
 * covering the physical screen centre. The transparent full-screen HUD root
 * is deliberately not treated as an occluding rectangle. */
static float hud_visible(int cs,uint32_t *panel)
{
    static uint32_t managers[2], tables[2];
#ifdef VOID_HAS_CASTAWAY
    uint32_t manager=cs?s2_touch_cs_owner_manager():s2_touch_owner_manager();
#else
    if (cs) return 1;
    uint32_t manager=s2_touch_owner_manager();
#endif
#ifdef VOID_HAS_CASTAWAY
    if (cs && !manager && void_vm_readable(0x014440ECu,4)) {
        uint32_t owner=MEM32(0x014440ECu);
        uint32_t iface=owner && void_vm_readable(owner,0x70)?MEM32(owner+0x6C):0;
        uint32_t scene=iface>=0xE8?iface-0xE8:0;
        if (scene && void_vm_readable(scene,8) && MEM32(scene)==0x011B6290u) manager=MEM32(scene+4);
    }
#endif
    if (manager && void_vm_readable(manager,0x48)) { managers[cs]=manager; tables[cs]=MEM32(manager); }
    else manager=managers[cs];
    if (!manager || !void_vm_readable(manager,0x48) || MEM32(manager)!=tables[cs]) return 1;
    uint32_t root=MEM32(manager+(cs?0x40:0x44));
    if (!root || !void_vm_readable(root,0xEC) || MEM32(root+4)!=manager || MEM32(root+0x58)) return 1;
    float rx=(int)MEM32(root+0x24), ry=(int)MEM32(root+0x28);
    float rw=(int)MEM32(root+0x2C)-rx, rh=(int)MEM32(root+0x30)-ry;
    if (!(rw>0 && rh>0)) return 1;
    float top=rh, rightmost=0;
    struct { uint32_t w; int hud; } stack[256];
    unsigned n=1, budget=0; stack[0].w=root; stack[0].hud=0;
    while (n && ++budget<4096) {
        --n; uint32_t w=stack[n].w; int under=stack[n].hud;
        if (!visible(w,cs,manager)) continue;
        under|=MEM32(w+0x10)==0x77D986A1u;
        float l=(int)MEM32(w+0x24)-rx,t=(int)MEM32(w+0x28)-ry;
        float r=(int)MEM32(w+0x2C)-rx,b=(int)MEM32(w+0x30)-ry;
        /* Catalog grids include transparent headroom; the painted plate is the occluder. */
        uint32_t vt=MEM32(w);
        int plate=MEM32(w+0x10) && (vt==(cs?0x011CC370u:0xA0E541A8u) ||
                    vt==(cs?0x011CC088u:0xA0E54B18u));
        if (under && plate && r>l && t>rh*.45f && b>=rh*.94f) {
            if (r>rightmost) rightmost=r;
            if (l<=rw*.5f && r>rw*.5f && t<top) { top=t; *panel=w; }
        }
        uint32_t list=MEM32(w+0x54);
        uint32_t head=list && void_vm_readable(list,4)?MEM32(list):0;
        uint32_t node=head && void_vm_readable(head,12)?MEM32(head):0;
        for (unsigned k=0;node && node!=head && k<2048 && n<256 && void_vm_readable(node,12);++k) {
            uint32_t child=MEM32(node+8); node=MEM32(node);
            if (child!=w && void_vm_readable(child,0x5C) && MEM32(child+0x58)==w) {
                stack[n].w=child; stack[n++].hud=under;
            }
        }
    }
    /* Folded chrome can straddle centre by a few pixels. Require painted
     * bottom panels to extend meaningfully beyond it (4% of screen width). */
    return s2_camera_hud_visible(top/rh,rw,rightmost);
}
static int local(uint32_t p,float v[3])
{
    if (!void_vm_readable(p,28)) return 0;
    float x=cf(p+12),y=cf(p+16),z=cf(p+20),w=cf(p+24);
    float norm=x*x+y*y+z*z+w*w;
    if (!(norm>.99f && norm<1.01f)) return 0;
    float a=v[0]-cf(p),b=v[1]-cf(p+4),c=v[2]-cf(p+8);
    v[0]=(1-2*y*y-2*z*z)*a+2*(x*y+z*w)*b+2*(x*z-y*w)*c;
    v[1]=2*(x*y-z*w)*a+(1-2*x*x-2*z*z)*b+2*(y*z+x*w)*c;
    v[2]=2*(x*z+y*w)*a+2*(y*z-x*w)*b+(1-2*x*x-2*y*y)*c;
    return 1;
}
void s2_camera_hud_projection(uint32_t viewer,uint32_t slot,unsigned aspect_off)
{
    install();
    int cs=aspect_off==0xF8;
    if (!slot || !viewer || !void_vm_readable(slot,0xCC) || MEM32(slot) || MEM8(slot+4) ||
        !void_vm_readable(viewer+aspect_off,12)) return;
    unsigned context=s2_touch_context();
    if (context&(S2_TOUCH_CAS|S2_TOUCH_CHOOSER|S2_TOUCH_TOWN|S2_TOUCH_LOADING|S2_TOUCH_OPTIONS)) return;
    if (!s2_ui_live_mode()) return;
    void_regs saved; void_regs_save(&saved);
    uint32_t service=void_call_guest(cs?0x0042CE9Fu:0xA0211DA3u,0,NULL,0);
    uint32_t view=cg(service,0xD4),entry=cg(view,0x94),program=cg(view,cs?0xA4:0xA0);
    void_regs_load(&saved);
    /* CS exposes the program executor; Base +A0 is the CameraMan camera interface. */
    if (cs && program && void_vm_readable(program,0x30) && MEM8(program+0x29)) return;
    if (!cs && ((program && entry==program) || (view && void_vm_readable(view+0x0C,4) && MEM32(view+0x0C)))) return;
    if (!view || !void_vm_readable(view+0x24,4) || MEM32(view+0x24)+0x0C!=viewer) return;
    uint32_t adjust=cs?0x4BC:0x4A8, vt=cs?0x011F7418u:0xA0DBA6FCu;
    uint32_t camera=entry>adjust?entry-adjust:0;
    if (!camera || !void_vm_readable(camera,adjust+4) || MEM32(camera)!=vt || !framing(camera)->active) return;
    float point[3],m[16]; unsigned focus=cs?0x168:0x16C;
    for (unsigned i=0;i<3;++i) point[i]=cf(camera+focus+4*i);
    if (!local(viewer+0x44,point) || !local(slot+0x58,point)) return;
    for (unsigned i=0;i<16;++i) { m[i]=cf(slot+0x74+4*i); if (!isfinite(m[i])) return; }
    float clip_y=m[4]*point[0]+m[5]*point[1]+m[6]*point[2]+m[7];
    float clip_w=m[12]*point[0]+m[13]*point[1]+m[14]*point[2]+m[15];
    if (!(clip_w>.01f)) return;
    float y=(1-clip_y/clip_w)*.5f;
    uint32_t panel=0; float v=hud_visible(cs,&panel),shift=s2_camera_hud_shift(y,v);
    s2_camera_shift_projection(m,shift);
    if (void_vm_writable(slot+0x74,64)) memcpy(GPTR(slot+0x74),m,64);
    static int diagnostics=-1; static uint64_t next;
    if (diagnostics<0) diagnostics=getenv("PORT_OPTION_TOUCH_DIAGNOSTICS")!=NULL;
    uint64_t now=void_monotonic_ns();
    if (diagnostics && now>=next) {
        next=now+UINT64_C(1000000000);
        void_log("[camera-hud] %s c=%08X hud=%08X v=%.4f y=%.5f->%.5f shift=%.5f",cs?"cs":"base",camera,panel,v,y,y-shift,shift);
    }
}
