package org.personal.gameconsole.android;

import org.json.JSONArray;
import org.json.JSONException;
import org.json.JSONObject;
import java.nio.ByteBuffer;
import java.nio.ByteOrder;
import java.nio.charset.StandardCharsets;
import java.util.ArrayList;
import java.util.HashMap;
import java.util.List;
import java.util.Map;

/** Bounded GLB 2.0 subset for player-supplied static, uncompressed triangle models. */
final class GlbReader {
    static final int MAX_BYTES=48*1024*1024;
    private final JSONObject root;
    private final ByteBuffer bin;
    private final Map<Integer,List<SceneModel.Part>> meshCache=new HashMap<>();
    private final Map<Integer,SceneModel.Material> materialCache=new HashMap<>();
    private final ArrayList<SceneModel.Part> output=new ArrayList<>();
    private int vertices,indices,nodesVisited,decodedVertices,decodedIndices,textureBytes;
    private GlbReader(JSONObject root,ByteBuffer bin){this.root=root;this.bin=bin;}
    static SceneModel read(byte[] bytes,String name) throws JSONException {
        if(bytes.length<24||bytes.length>MAX_BYTES)throw bad("GLB is too small or exceeds 48 MB");
        ByteBuffer b=ByteBuffer.wrap(bytes).order(ByteOrder.LITTLE_ENDIAN);
        if(b.getInt()!=0x46546c67||b.getInt()!=2||b.getInt()!=bytes.length)throw bad("Expected binary glTF 2.0");
        int jsonLength=b.getInt(),jsonType=b.getInt();
        if(jsonType!=0x4e4f534a||jsonLength<2||jsonLength>4*1024*1024||jsonLength>b.remaining()||jsonLength%4!=0)throw bad("Invalid GLB JSON chunk");
        byte[] json=new byte[jsonLength];b.get(json);
        if(b.remaining()<8)throw bad("GLB is missing its embedded binary geometry");
        int binLength=b.getInt(),binType=b.getInt();
        if(binType!=0x004e4942||binLength<=0||binLength>b.remaining()||binLength%4!=0)throw bad("Invalid GLB binary chunk");
        ByteBuffer bin=b.slice().order(ByteOrder.LITTLE_ENDIAN);bin.limit(binLength);
        JSONObject root=new JSONObject(new String(json,StandardCharsets.UTF_8).trim());
        if(!"2.0".equals(root.getJSONObject("asset").getString("version")))throw bad("Only glTF 2.0 is supported");
        JSONArray buffers=root.getJSONArray("buffers");
        if(buffers.length()!=1||buffers.getJSONObject(0).has("uri")||buffers.getJSONObject(0).getInt("byteLength")>binLength)throw bad("External buffers are not supported");
        JSONArray required=root.optJSONArray("extensionsRequired");
        if(required!=null)for(int i=0;i<required.length();i++)if(!"KHR_materials_unlit".equals(required.getString(i)))throw bad("Unsupported required extension: "+required.getString(i));
        GlbReader reader=new GlbReader(root,bin);
        return reader.scene(name);
    }
    private SceneModel scene(String name) throws JSONException {
        JSONArray nodes=root.getJSONArray("nodes");if(nodes.length()>512)throw bad("Too many nodes");
        JSONArray scenes=root.getJSONArray("scenes");JSONArray roots=scenes.getJSONObject(root.optInt("scene",0)).getJSONArray("nodes");
        boolean[] visiting=new boolean[nodes.length()];
        for(int i=0;i<roots.length();i++)visit(roots.getInt(i),SceneModel.identity(),visiting,0);
        return SceneModel.normalize(name,output);
    }
    private void visit(int n,float[] parent,boolean[] visiting,int depth) throws JSONException {
        if(n<0||n>=visiting.length||visiting[n]||depth>64||++nodesVisited>1024)throw bad("Invalid or cyclic node hierarchy");
        visiting[n]=true;JSONObject node=root.getJSONArray("nodes").getJSONObject(n);
        if(node.has("skin"))throw bad("Skinned models are not supported by this static preview yet");
        float[] world=SceneModel.mul(parent,nodeTransform(node));
        if(node.has("mesh")){
            int meshIndex=node.getInt("mesh");List<SceneModel.Part> parts=meshCache.get(meshIndex);
            if(parts==null){parts=mesh(meshIndex);meshCache.put(meshIndex,parts);}
            for(SceneModel.Part p:parts){
                vertices+=p.mesh.vertices.length/8;indices+=p.mesh.indices.length;
                if(output.size()>=96||vertices>300000||indices>1500000)throw bad("Model exceeds preview geometry limits");
                output.add(new SceneModel.Part(p.mesh,p.material,world));
            }
        }
        JSONArray children=node.optJSONArray("children");if(children!=null)for(int i=0;i<children.length();i++)visit(children.getInt(i),world,visiting,depth+1);
        visiting[n]=false;
    }
    private static float[] nodeTransform(JSONObject o)throws JSONException{
        if(o.has("matrix"))return vec(o.getJSONArray("matrix"),16);
        float[] t=o.has("translation")?vec(o.getJSONArray("translation"),3):new float[3];
        float[] r=o.has("rotation")?vec(o.getJSONArray("rotation"),4):new float[]{0,0,0,1};
        float[] s=o.has("scale")?vec(o.getJSONArray("scale"),3):new float[]{1,1,1};
        if(Math.abs(s[0])<1e-8||Math.abs(s[1])<1e-8||Math.abs(s[2])<1e-8)throw bad("Degenerate node scale");
        return SceneModel.mul(SceneModel.mul(SceneModel.translation(t[0],t[1],t[2]),SceneModel.rotation(r[0],r[1],r[2],r[3])),SceneModel.scale(s[0],s[1],s[2]));
    }
    private static float[] vec(JSONArray a,int len)throws JSONException{if(a.length()!=len)throw bad("Incorrect vector size");float[] v=new float[len];for(int i=0;i<len;i++){v[i]=(float)a.getDouble(i);if(!Float.isFinite(v[i])||Math.abs(v[i])>1e9f)throw bad("Invalid numeric value");}return v;}
    private List<SceneModel.Part> mesh(int index)throws JSONException{
        JSONArray ps=root.getJSONArray("meshes").getJSONObject(index).getJSONArray("primitives");
        if(ps.length()>96)throw bad("Too many mesh primitives");List<SceneModel.Part> result=new ArrayList<>();
        for(int i=0;i<ps.length();i++){
            JSONObject p=ps.getJSONObject(i);if(p.optInt("mode",4)!=4||p.has("targets"))throw bad("Only static triangle primitives are supported");
            if(p.has("extensions"))throw bad("Compressed or extended mesh primitives are not supported yet");
            JSONObject attrs=p.getJSONObject("attributes");Accessor pos=access(attrs.getInt("POSITION"),"VEC3");
            if(pos.component!=5126||pos.count>300000-decodedVertices)throw bad("POSITION exceeds the preview geometry budget");
            decodedVertices+=pos.count;
            Accessor norm=attrs.has("NORMAL")?access(attrs.getInt("NORMAL"),"VEC3"):null;
            Accessor uv=attrs.has("TEXCOORD_0")?access(attrs.getInt("TEXCOORD_0"),"VEC2"):null;
            if(norm!=null&&(norm.count!=pos.count||norm.component!=5126))throw bad("Unsupported NORMAL accessor");
            if(uv!=null&&(uv.count!=pos.count||uv.component!=5126))throw bad("Unsupported TEXCOORD_0 accessor");
            float[] v=new float[pos.count*8];for(int j=0;j<pos.count;j++){for(int k=0;k<3;k++){v[j*8+k]=pos.f(j,k);if(norm!=null)v[j*8+3+k]=norm.f(j,k);}if(uv!=null){v[j*8+6]=uv.f(j,0);v[j*8+7]=uv.f(j,1);}}
            int[] ix;
            if(p.has("indices")){Accessor a=access(p.getInt("indices"),"SCALAR");if(a.count>1500000-decodedIndices||!(a.component==5121||a.component==5123||a.component==5125))throw bad("Unsupported triangle index accessor");ix=new int[a.count];for(int j=0;j<ix.length;j++){ix[j]=a.index(j);if(ix[j]<0||ix[j]>=pos.count)throw bad("Index outside mesh");}}
            else {if(pos.count>1500000-decodedIndices)throw bad("Index budget exceeded");ix=new int[pos.count];for(int j=0;j<ix.length;j++)ix[j]=j;}
            decodedIndices+=ix.length;
            if(ix.length<3||ix.length%3!=0)throw bad("Invalid triangle index count");
            if(norm==null)generateNormals(v,ix);
            SceneModel.Material material=material(p.optInt("material",-1));
            if(material.image!=null&&uv==null)throw bad("Textured mesh has no TEXCOORD_0");
            result.add(new SceneModel.Part(new SceneModel.Mesh(v,ix),material,SceneModel.identity()));
        }return result;
    }
    private static void generateNormals(float[] v,int[] ix){
        for(int i=0;i<ix.length;i+=3){int a=ix[i]*8,b=ix[i+1]*8,c=ix[i+2]*8;float x=v[b]-v[a],y=v[b+1]-v[a+1],z=v[b+2]-v[a+2],u=v[c]-v[a],q=v[c+1]-v[a+1],w=v[c+2]-v[a+2];float nx=y*w-z*q,ny=z*u-x*w,nz=x*q-y*u;for(int j=0;j<3;j++){int k=ix[i+j]*8;v[k+3]+=nx;v[k+4]+=ny;v[k+5]+=nz;}}
        for(int i=0;i<v.length;i+=8){float x=v[i+3],y=v[i+4],z=v[i+5],n=(float)Math.sqrt(x*x+y*y+z*z);if(n<1e-8f||!Float.isFinite(n)){v[i+3]=0;v[i+4]=1;v[i+5]=0;}else{v[i+3]/=n;v[i+4]/=n;v[i+5]/=n;}}
    }
    private SceneModel.Material material(int index)throws JSONException{
        if(index<0)return SceneModel.Material.solid(.80f,.84f,.88f);
        SceneModel.Material saved=materialCache.get(index);if(saved!=null)return saved;
        JSONObject m=root.getJSONArray("materials").getJSONObject(index),p=m.optJSONObject("pbrMetallicRoughness");
        float[] color={1,1,1,1};byte[] image=null;float cutoff=0;
        if(p!=null&&p.has("baseColorFactor"))color=vec(p.getJSONArray("baseColorFactor"),4);
        if(p!=null&&p.has("baseColorTexture")){
            JSONObject texture=p.getJSONObject("baseColorTexture");if(texture.optInt("texCoord",0)!=0||texture.has("extensions"))throw bad("Only TEXCOORD_0 textures are supported");
            JSONObject tex=root.getJSONArray("textures").getJSONObject(texture.getInt("index"));
            JSONObject img=root.getJSONArray("images").getJSONObject(tex.getInt("source"));
            String mime=img.getString("mimeType");if(img.has("uri")||!(mime.equals("image/png")||mime.equals("image/jpeg")))throw bad("Only embedded PNG/JPEG textures are supported");
            int[] range=view(img.getInt("bufferView"));if(range[1]>12*1024*1024||range[1]>24*1024*1024-textureBytes)throw bad("Embedded image memory budget exceeded");textureBytes+=range[1];image=new byte[range[1]];ByteBuffer copy=bin.duplicate();copy.position(range[0]);copy.get(image);
        }
        String alpha=m.optString("alphaMode","OPAQUE");if(alpha.equals("MASK"))cutoff=(float)m.optDouble("alphaCutoff",.5);else if(!alpha.equals("OPAQUE"))throw bad("Blended materials are not supported yet");
        JSONObject extensions=m.optJSONObject("extensions");boolean unlit=extensions!=null&&extensions.has("KHR_materials_unlit");
        saved=new SceneModel.Material(color,image,false,unlit,cutoff);materialCache.put(index,saved);return saved;
    }
    private int[] view(int index)throws JSONException{
        JSONObject v=root.getJSONArray("bufferViews").getJSONObject(index);int start=v.optInt("byteOffset",0),length=v.getInt("byteLength");
        if(v.optInt("buffer",0)!=0||start<0||length<0||(long)start+length>bin.limit())throw bad("Invalid buffer view");return new int[]{start,length,v.optInt("byteStride",0)};
    }
    private Accessor access(int index,String type)throws JSONException{
        JSONObject a=root.getJSONArray("accessors").getJSONObject(index);if(a.has("sparse")||!type.equals(a.getString("type")))throw bad("Unsupported accessor");int component=a.getInt("componentType"),count=a.getInt("count"),n=type.equals("VEC3")?3:type.equals("VEC2")?2:1;
        int size=component==5121?1:component==5123?2:(component==5125||component==5126)?4:0;
        int[] view=view(a.getInt("bufferView"));int offset=a.optInt("byteOffset",0),stride=view[2]==0?n*size:view[2];
        if(size==0||count<=0||count>1500000||offset<0||stride<n*size||stride>256||stride%size!=0||offset%size!=0||(long)offset+(long)(count-1)*stride+n*size>view[1])throw bad("Accessor exceeds buffer view");
        return new Accessor(view[0]+offset,stride,component,count);
    }
    private final class Accessor {
        final int offset,stride,component,count;Accessor(int o,int s,int c,int n){offset=o;stride=s;component=c;count=n;}
        float f(int i,int c){float v=bin.getFloat(offset+i*stride+c*4);if(!Float.isFinite(v)||Math.abs(v)>1e9f)throw bad("Non-finite or oversized vertex");return v;}
        int index(int i){int o=offset+i*stride;return component==5121?bin.get(o)&255:component==5123?bin.getShort(o)&65535:bin.getInt(o);}
    }
    private static IllegalArgumentException bad(String message){return new IllegalArgumentException(message);}
}
