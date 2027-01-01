package org.personal.gameconsole.android;

import java.util.ArrayList;
import java.util.Collections;
import java.util.List;

/** Immutable, renderer-neutral static scene. Vertex layout is position, normal, UV. */
final class SceneModel {
    static final class Mesh {
        final float[] vertices;
        final int[] indices;
        Mesh(float[] vertices,int[] indices) {
            if(vertices.length<24 || vertices.length%8!=0 || indices.length<3 || indices.length%3!=0)
                throw new IllegalArgumentException("Invalid triangle mesh");
            for(int i:indices) if(i<0 || i>=vertices.length/8) throw new IllegalArgumentException("Index outside mesh");
            for(float f:vertices) if(!Float.isFinite(f)) throw new IllegalArgumentException("Non-finite vertex");
            this.vertices=vertices;this.indices=indices;
        }
    }
    static final class Material {
        final float[] color;
        final byte[] image;
        final boolean live, unlit;
        final float alphaCutoff;
        Material(float[] color,byte[] image,boolean live,boolean unlit,float cutoff){
            this.color=color;this.image=image;this.live=live;this.unlit=unlit;this.alphaCutoff=cutoff;
        }
        static Material solid(float r,float g,float b){return new Material(new float[]{r,g,b,1},null,false,false,0);}
    }
    static final class Part {
        final Mesh mesh; final Material material; final float[] transform;
        Part(Mesh mesh,Material material,float[] transform){this.mesh=mesh;this.material=material;this.transform=transform;}
    }
    final List<Part> parts;
    final String name;
    final boolean live;
    SceneModel(String name,List<Part> parts,boolean live){this.name=name;this.parts=Collections.unmodifiableList(new ArrayList<>(parts));this.live=live;}

    /** Column-major matrices, matching glTF and OpenGL. */
    static float[] identity(){return new float[]{1,0,0,0, 0,1,0,0, 0,0,1,0, 0,0,0,1};}
    static float[] mul(float[] a,float[] b){float[] r=new float[16];for(int col=0;col<4;col++)for(int row=0;row<4;row++)for(int k=0;k<4;k++)r[col*4+row]+=a[k*4+row]*b[col*4+k];return r;}
    static float[] translation(float x,float y,float z){float[] m=identity();m[12]=x;m[13]=y;m[14]=z;return m;}
    static float[] scale(float x,float y,float z){float[] m=identity();m[0]=x;m[5]=y;m[10]=z;return m;}
    static float[] rotation(float x,float y,float z,float w){
        float n=(float)Math.sqrt(x*x+y*y+z*z+w*w);if(n<1e-8f)return identity();x/=n;y/=n;z/=n;w/=n;
        return new float[]{1-2*y*y-2*z*z,2*x*y+2*z*w,2*x*z-2*y*w,0,
            2*x*y-2*z*w,1-2*x*x-2*z*z,2*y*z+2*x*w,0,
            2*x*z+2*y*w,2*y*z-2*x*w,1-2*x*x-2*y*y,0,0,0,0,1};
    }
    static float[] transform(float[] m,float x,float y,float z){return new float[]{m[0]*x+m[4]*y+m[8]*z+m[12],m[1]*x+m[5]*y+m[9]*z+m[13],m[2]*x+m[6]*y+m[10]*z+m[14]};}
    static float[] trs(float x,float y,float z,float sx,float sy,float sz){return mul(translation(x,y,z),scale(sx,sy,sz));}

    static Mesh box(){
        float[][] faces={
            {-1,-1,1, 1,-1,1, 1,1,1, -1,1,1}, {1,-1,-1, -1,-1,-1, -1,1,-1, 1,1,-1},
            {1,-1,1,1,-1,-1,1,1,-1,1,1,1}, {-1,-1,-1,-1,-1,1,-1,1,1,-1,1,-1},
            {-1,1,1,1,1,1,1,1,-1,-1,1,-1}, {-1,-1,-1,1,-1,-1,1,-1,1,-1,-1,1}};
        float[][] normals={{0,0,1},{0,0,-1},{1,0,0},{-1,0,0},{0,1,0},{0,-1,0}};
        float[] v=new float[24*8];int[] indices=new int[36];float[] uv={0,1,1,1,1,0,0,0};
        for(int f=0;f<6;f++){
            for(int i=0;i<4;i++){int o=(f*4+i)*8;System.arraycopy(faces[f],i*3,v,o,3);System.arraycopy(normals[f],0,v,o+3,3);System.arraycopy(uv,i*2,v,o+6,2);}
            int k=f*6,p=f*4;indices[k]=p;indices[k+1]=p+1;indices[k+2]=p+2;indices[k+3]=p;indices[k+4]=p+2;indices[k+5]=p+3;
        }
        return new Mesh(v,indices);
    }
    static Mesh quad(){return new Mesh(new float[]{-1,-1,0,0,0,1,0,1, 1,-1,0,0,0,1,1,1, 1,1,0,0,0,1,1,0, -1,1,0,0,0,1,0,0},new int[]{0,1,2,0,2,3});}
    static Mesh diamond(){
        float[] p={0,1,0, 1,0,0, 0,0,1, -1,0,0, 0,0,-1, 0,-1,0};
        int[] i={0,2,1,0,3,2,0,4,3,0,1,4,5,1,2,5,2,3,5,3,4,5,4,1};
        float[] v=new float[i.length*8];int[] idx=new int[i.length];
        for(int t=0;t<i.length;t+=3){float[] a=point(p,i[t]),b=point(p,i[t+1]),c=point(p,i[t+2]);float[] n=normal(a,b,c);for(int k=0;k<3;k++){int j=t+k;System.arraycopy(p,i[j]*3,v,j*8,3);System.arraycopy(n,0,v,j*8+3,3);idx[j]=j;}}
        return new Mesh(v,idx);
    }
    private static float[] point(float[] p,int i){return new float[]{p[i*3],p[i*3+1],p[i*3+2]};}
    static float[] normal(float[] a,float[] b,float[] c){float x=b[0]-a[0],y=b[1]-a[1],z=b[2]-a[2],u=c[0]-a[0],v=c[1]-a[1],w=c[2]-a[2];float[] n={y*w-z*v,z*u-x*w,x*v-y*u};float m=(float)Math.sqrt(n[0]*n[0]+n[1]*n[1]+n[2]*n[2]);if(m<1e-12f)return new float[]{0,1,0};for(int j=0;j<3;j++)n[j]/=m;return n;}

    /** An original geometry-only GPU test scene, never a cartridge level. */
    static SceneModel sample(){
        List<Part> p=new ArrayList<>();Mesh b=box();
        p.add(new Part(b,Material.solid(.10f,.18f,.22f),trs(0,-1.15f,0,2.2f,.16f,2.2f)));
        p.add(new Part(b,Material.solid(.35f,.47f,.51f),trs(0,-.85f,0,1.1f,.16f,1.1f)));
        p.add(new Part(diamond(),Material.solid(.23f,.91f,.73f),trs(0,.3f,0,.66f,.95f,.66f)));
        p.add(new Part(b,Material.solid(.95f,.58f,.25f),mul(trs(-1.35f,-.45f,.50f,.32f,.48f,.32f),rotation(0,.3f,0,.95f))));
        p.add(new Part(b,Material.solid(.51f,.49f,.96f),mul(trs(1.3f,-.6f,-.55f,.38f,.33f,.38f),rotation(0,-.25f,0,.96f))));
        return new SceneModel("Original geometry test",p,false);
    }
    /** Actual emulated framebuffer on a generic 3D display, not an enhanced game scene. */
    static SceneModel liveDisplay(){
        List<Part> p=new ArrayList<>();Mesh b=box();
        p.add(new Part(b,Material.solid(.065f,.15f,.18f),trs(0,-.13f,-.14f,2.05f,1.42f,.16f)));
        p.add(new Part(b,Material.solid(.22f,.81f,.67f),trs(0,-1.65f,-.18f,1.35f,.11f,.52f)));
        p.add(new Part(b,Material.solid(.16f,.26f,.31f),trs(0,-1.40f,-.20f,.25f,.20f,.18f)));
        p.add(new Part(quad(),new Material(new float[]{1,1,1,1},null,true,true,0),trs(0,0,.034f,1.85f,1.23f,1)));
        return new SceneModel("Live 3D display",p,true);
    }
    static SceneModel normalize(String name,List<Part> parts){
        if(parts.isEmpty())throw new IllegalArgumentException("No supported triangle primitives");
        float[] lo={Float.POSITIVE_INFINITY,Float.POSITIVE_INFINITY,Float.POSITIVE_INFINITY},hi={Float.NEGATIVE_INFINITY,Float.NEGATIVE_INFINITY,Float.NEGATIVE_INFINITY};
        for(Part p:parts)for(int i=0;i<p.mesh.vertices.length;i+=8){float[] v=transform(p.transform,p.mesh.vertices[i],p.mesh.vertices[i+1],p.mesh.vertices[i+2]);for(int a=0;a<3;a++){if(!Float.isFinite(v[a]))throw new IllegalArgumentException("Invalid model transform");lo[a]=Math.min(lo[a],v[a]);hi[a]=Math.max(hi[a],v[a]);}}
        float span=Math.max(hi[0]-lo[0],Math.max(hi[1]-lo[1],hi[2]-lo[2]));if(span<1e-8f||!Float.isFinite(span))throw new IllegalArgumentException("Model has no finite extent");
        float s=2.8f/span;float[] root=mul(scale(s,s,s),translation(-(lo[0]+hi[0])/2,-(lo[1]+hi[1])/2,-(lo[2]+hi[2])/2));
        List<Part> result=new ArrayList<>();for(Part p:parts)result.add(new Part(p.mesh,p.material,mul(root,p.transform)));return new SceneModel(name,result,false);
    }
}
