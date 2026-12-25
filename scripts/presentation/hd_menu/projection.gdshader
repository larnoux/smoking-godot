shader_type spatial;
render_mode unshaded, cull_disabled, fog_disabled;
uniform mat4 p0;
uniform mat4 p1;
uniform mat4 p2;
uniform vec3 eye;
uniform vec3 rt;
uniform vec3 up;
uniform vec3 fw;
uniform vec2 lens;
varying vec4 v0;
varying vec4 v1;
varying vec4 v2;
void vertex(){
vec4 a=vec4(VERTEX,1.0);v0=p0*a;v1=p1*a;v2=p2*a;
vec3 d=VERTEX-eye;float z=dot(d,fw);
POSITION=vec4(dot(d,rt)*lens.x,-dot(d,up)*lens.y,.10025062-1.00501253*z,z);
}
uniform sampler2D a0 : filter_linear_mipmap, repeat_disable;
uniform sampler2D a1 : filter_linear_mipmap, repeat_disable;
uniform sampler2D a2 : filter_linear_mipmap, repeat_disable;
uniform sampler2D z0 : filter_nearest, repeat_enable;
uniform sampler2D z1 : filter_nearest, repeat_enable;
uniform sampler2D z2 : filter_nearest, repeat_enable;
uniform sampler2D l0 : filter_linear_mipmap, repeat_disable;
uniform sampler2D l1 : filter_linear_mipmap, repeat_disable;
uniform sampler2D l2 : filter_linear_mipmap, repeat_disable;
uniform sampler2D l3 : filter_linear_mipmap, repeat_disable;
uniform sampler2D l4 : filter_linear_mipmap, repeat_disable;
uniform vec2 strength[5];
uniform sampler2D oil : filter_linear_mipmap, repeat_disable;
uniform float oil_strength;
uniform vec4 rect[5];
uniform bool room;
uniform float t;
vec3 glow(sampler2D atlas,vec2 xy,vec4 box,vec2 k,bool cards){
 vec2 a=(xy-box.xy)/box.zw;
 if(any(lessThan(a,vec2(0.)))||any(greaterThanEqual(a,vec2(1.)))) return vec3(0.);
 if(cards) return texture(atlas,a).rgb*k.x;
 a.y*=.5;
 return texture(atlas,a).rgb*k.x+texture(atlas,a+vec2(0.,.5)).rgb*k.y;
}
vec4 sampleView(vec4 q,sampler2D img,sampler2D z){
 vec3 p=q.xyz/q.w*.5+.5;
 vec2 edge=min(p.xy,1.-p.xy);
 float seen=1.-smoothstep(.00005,.00036,(p.z-textureLod(z,p.xy,0.).r)*q.w*q.w);
 vec2 st=vec2(p.x,1.-p.y);if(room)st.y/=.30;
 vec3 c=texture(img,st,-.48).rgb;
 return vec4(c,seen*smoothstep(-.0005,.001,min(edge.x,edge.y)));
}
// Inverse of the measured Compatibility grayscale ramp. Inputs are display RGB.
vec3 display_compensate(vec3 c){
 vec3 v=clamp(c,vec3(0.0),vec3(1.0))*255.0;
 vec3 d=mix(vec3(7.05),vec3(5.2),clamp(v/8.0,vec3(0.),vec3(1.)));
 d=mix(d,vec3(3.1),clamp((v-8.)/14.,vec3(0.),vec3(1.)));
 d=mix(d,vec3(1.45),clamp((v-22.)/18.,vec3(0.),vec3(1.)));
 d=mix(d,vec3(0.),clamp((v-40.)/25.,vec3(0.),vec3(1.)));
 return (v+d)/255.;
}
uniform bool matched = true;
uniform bool fast = false;
void fragment(){
 vec3 rgb;
 vec4 c=sampleView(v2,a2,z2);
 if(fast && t>=1.0 && c.a>=1.0){
    rgb=c.rgb;
 }else{
 vec4 a=sampleView(v0,a0,z0),b=sampleView(v1,a1,z1);
 // Match the first two tabletop projections to the final view.
 // Fade by camera phase so disocclusion fallback at rest stays exact.
 if(matched && !room && t<1.0){
    vec3 gain=vec3(.955,1.005,1.05);
    a.rgb*=gain;
    b.rgb*=gain;
 }
 float x=smoothstep(.25,.625,t),y=smoothstep(.625,1.,t);
 vec3 w=vec3(1.-x,x-y,y),vis=vec3(a.w,b.w,c.w);
 vec3 weights=w*vis;float missing=1.-dot(weights,vec3(1.));
 weights+=missing*vis*(w+vec3(.07,.18,.12));
 float s=dot(weights,vec3(1.));if(s<.0001){weights=w;s=1.;}
 rgb=(a.rgb*weights.x+b.rgb*weights.y+c.rgb*weights.z)/s;
 }
 vec2 at=(v2.xy/v2.w)*vec2(1920.,-1080.)+vec2(1920.,1080.);
 if(!room && t>.999){
    if(strength[0].x>0.) rgb+=glow(l0,at,rect[0],strength[0],false);
    if(strength[1].x>0.) rgb+=glow(l1,at,rect[1],strength[1],false);
    if(strength[2].x>0.) rgb+=glow(l2,at,rect[2],strength[2],false);
    if(strength[3].x>0.) rgb+=glow(l3,at,rect[3],strength[3],false);
    if(strength[4].x>0.) rgb+=glow(l4,at,rect[4],strength[4],true);
    if(oil_strength>0.){
        vec2 uv=(at-vec2(2784.,0.))/vec2(576.,864.);
        if(all(greaterThanEqual(uv,vec2(0.)))&&all(lessThan(uv,vec2(1.)))){
            vec4 bottle=texture(oil,uv);
            rgb+=bottle.rgb*bottle.a*oil_strength;
        }
    }
 }
 ALBEDO=display_compensate(rgb);
}
