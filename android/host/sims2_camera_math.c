/* Pure framing math; also compiled by the standalone cam4 host check. */
float s2_camera_hud_shift(float y,float visible)
{
    if (!(y>=.35f && y<10.f && visible>0.f && visible<1.f)) return 0.f;
    float shift=(1.f-visible)*.5f;
    /* A small desktop HUD needs correspondingly less compensation. */
    if (visible>.8f) shift*=(1.f-visible)/.2f;
    if (shift>y-.35f) shift=y-.35f;
    return shift;
}

void s2_camera_shift_projection(float m[16],float shift)
{
    /* y_screen=(1-clip_y/clip_w)/2: translating up adds +2*shift*W. */
    for (unsigned i=0;i<4;++i) m[4+i]+=2.f*shift*m[12+i];
}

/* A folded right-hand trim is not the large bottom HUD panel. */
float s2_camera_hud_visible(float visible,float width,float right)
{
    return width>0.f && right>width*.54f ? visible:1.f;
}
