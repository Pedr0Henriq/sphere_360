#!/usr/bin/env python3
"""Creates a small offline WebGL viewer next to an equirectangular image."""

from __future__ import annotations

import argparse
import shutil
from pathlib import Path


HTML = r'''<!doctype html><html lang="pt-BR"><head><meta charset="utf-8">
<meta name="viewport" content="width=device-width,initial-scale=1">
<title>Sphere360 — Panorama 360°</title>
<style>
html,body{margin:0;width:100%;height:100%;overflow:hidden;background:#10151c;color:#fff;font:14px system-ui,sans-serif}
canvas{display:block;width:100vw;height:100vh;touch-action:none;cursor:grab}canvas:active{cursor:grabbing}
.info,.tools{position:fixed;background:#10151cdd;border:1px solid #ffffff30;border-radius:12px;padding:10px 14px;backdrop-filter:blur(8px)}
.info{top:14px;left:14px}.info small{color:#cbd5e1}.tools{bottom:16px;left:50%;transform:translateX(-50%);display:flex;gap:8px}
button{background:#26354a;color:#fff;border:1px solid #ffffff40;border-radius:8px;padding:8px 12px;font-size:16px;cursor:pointer}
</style></head><body>
<canvas id="c"></canvas><div class="info"><b>Sphere360 — Panorama 360° × 180°</b><br><small>Arraste para olhar • roda do mouse para zoom</small></div>
<div class="tools"><button id="in">＋</button><button id="out">−</button><button id="reset">⟳</button><button id="full">⛶</button></div>
<script>
const c=document.querySelector('#c'),gl=c.getContext('webgl',{antialias:false});
const vs='attribute vec2 p;void main(){gl_Position=vec4(p,0,1);}';
const fs=`precision highp float;uniform sampler2D t;uniform vec2 s;uniform float yaw,pitch,fov;const float P=3.14159265359;
void main(){vec2 q=2.*gl_FragCoord.xy/s-1.;float f=tan(fov*P/360.);vec3 F=vec3(cos(pitch)*cos(yaw),cos(pitch)*sin(yaw),sin(pitch));vec3 R=vec3(-sin(yaw),cos(yaw),0.);vec3 U=vec3(-sin(pitch)*cos(yaw),-sin(pitch)*sin(yaw),cos(pitch));vec3 d=normalize(F+R*q.x*(s.x/s.y)*f+U*q.y*f);float lo=atan(d.y,d.x),la=asin(clamp(d.z,-1.,1.));gl_FragColor=texture2D(t,vec2(fract(.5+lo/(2.*P)),.5+la/P));}`;
function sh(type,src){let x=gl.createShader(type);gl.shaderSource(x,src);gl.compileShader(x);if(!gl.getShaderParameter(x,gl.COMPILE_STATUS))throw Error(gl.getShaderInfoLog(x));return x}
let pr=gl.createProgram();gl.attachShader(pr,sh(gl.VERTEX_SHADER,vs));gl.attachShader(pr,sh(gl.FRAGMENT_SHADER,fs));gl.linkProgram(pr);gl.useProgram(pr);
let b=gl.createBuffer();gl.bindBuffer(gl.ARRAY_BUFFER,b);gl.bufferData(gl.ARRAY_BUFFER,new Float32Array([-1,-1,1,-1,-1,1,1,1]),gl.STATIC_DRAW);let a=gl.getAttribLocation(pr,'p');gl.enableVertexAttribArray(a);gl.vertexAttribPointer(a,2,gl.FLOAT,false,0,0);
let L={s:gl.getUniformLocation(pr,'s'),yaw:gl.getUniformLocation(pr,'yaw'),pitch:gl.getUniformLocation(pr,'pitch'),fov:gl.getUniformLocation(pr,'fov')};let yaw=-.7,pitch=0,fov=75;
let img=new Image();img.src='panorama.jpg';img.onload=()=>{let x=gl.createTexture();gl.bindTexture(gl.TEXTURE_2D,x);gl.pixelStorei(gl.UNPACK_FLIP_Y_WEBGL,true);gl.texImage2D(gl.TEXTURE_2D,0,gl.RGB,gl.RGB,gl.UNSIGNED_BYTE,img);gl.texParameteri(gl.TEXTURE_2D,gl.TEXTURE_WRAP_S,gl.REPEAT);gl.texParameteri(gl.TEXTURE_2D,gl.TEXTURE_WRAP_T,gl.CLAMP_TO_EDGE);gl.texParameteri(gl.TEXTURE_2D,gl.TEXTURE_MIN_FILTER,gl.LINEAR);gl.texParameteri(gl.TEXTURE_2D,gl.TEXTURE_MAG_FILTER,gl.LINEAR);draw()};
function draw(){let d=Math.min(devicePixelRatio||1,2),w=c.clientWidth*d,h=c.clientHeight*d;c.width=w;c.height=h;gl.viewport(0,0,w,h);gl.uniform2f(L.s,w,h);gl.uniform1f(L.yaw,yaw);gl.uniform1f(L.pitch,pitch);gl.uniform1f(L.fov,fov);gl.drawArrays(gl.TRIANGLE_STRIP,0,4)}
let down=false,lx=0,ly=0;c.onpointerdown=e=>{down=true;lx=e.clientX;ly=e.clientY;c.setPointerCapture(e.pointerId)};c.onpointerup=()=>down=false;c.onpointermove=e=>{if(!down)return;yaw-=(e.clientX-lx)/c.clientWidth*2*Math.PI;pitch=Math.max(-1.55,Math.min(1.55,pitch+(e.clientY-ly)/c.clientHeight*2));lx=e.clientX;ly=e.clientY;draw()};c.onwheel=e=>{e.preventDefault();fov=Math.max(25,Math.min(100,fov+Math.sign(e.deltaY)*4));draw()};
document.querySelector('#in').onclick=()=>{fov=Math.max(25,fov-8);draw()};document.querySelector('#out').onclick=()=>{fov=Math.min(100,fov+8);draw()};document.querySelector('#reset').onclick=()=>{yaw=-.7;pitch=0;fov=75;draw()};document.querySelector('#full').onclick=()=>document.documentElement.requestFullscreen?.();onresize=draw;
</script></body></html>'''


def main() -> None:
    parser = argparse.ArgumentParser()
    parser.add_argument("panorama", type=Path)
    parser.add_argument("output_dir", type=Path)
    args = parser.parse_args()
    args.output_dir.mkdir(parents=True, exist_ok=True)
    shutil.copy2(args.panorama, args.output_dir / "panorama.jpg")
    (args.output_dir / "viewer.html").write_text(HTML, encoding="utf-8")
    print(args.output_dir / "viewer.html")


if __name__ == "__main__":
    main()
