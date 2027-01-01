package org.personal.gameconsole.android;

import org.junit.Test;
import static org.junit.Assert.*;
import java.nio.ByteBuffer;
import java.nio.ByteOrder;
import java.nio.charset.StandardCharsets;

public final class GraphicsLogicTest {
    @Test public void originalSceneAndTransforms(){
        SceneModel scene=SceneModel.sample();assertEquals(5,scene.parts.size());
        assertEquals(36,SceneModel.box().indices.length);
        float[] p=SceneModel.transform(SceneModel.trs(2,3,4,2,2,2),1,1,1);
        assertArrayEquals(new float[]{4,5,6},p,.0001f);
        assertTrue(SceneModel.liveDisplay().parts.stream().anyMatch(x->x.material.live));
    }
    @Test public void embeddedTriangleWithGeneratedNormals() throws Exception {
        String json="""
            {"asset":{"version":"2.0"},"buffers":[{"byteLength":44}],
            "bufferViews":[{"buffer":0,"byteOffset":0,"byteLength":36},{"buffer":0,"byteOffset":36,"byteLength":6}],
            "accessors":[{"bufferView":0,"componentType":5126,"count":3,"type":"VEC3"},{"bufferView":1,"componentType":5123,"count":3,"type":"SCALAR"}],
            "meshes":[{"primitives":[{"attributes":{"POSITION":0},"indices":1}]}],
            "nodes":[{"mesh":0,"translation":[2,0,0]}],"scenes":[{"nodes":[0]}],"scene":0}
            """;
        SceneModel model=GlbReader.read(triangle(json),"Test triangle");assertEquals(1,model.parts.size());
        SceneModel.Part p=model.parts.get(0);assertEquals(3,p.mesh.indices.length);assertEquals(1f,p.mesh.vertices[5],.001f);
        float[] a=SceneModel.transform(p.transform,0,0,0),b=SceneModel.transform(p.transform,1,0,0);
        assertEquals(2.8f,b[0]-a[0],.001f);assertEquals(0,(a[0]+b[0])*.5f,.001f);
        try{GlbReader.read(triangle(json.replace("\"byteLength\":36","\"byteLength\":12")),"Invalid");fail("Out-of-bounds accessor accepted");}catch(IllegalArgumentException expected){}
        try{GlbReader.read(triangle(json.replace("\"byteLength\":44","\"byteLength\":44,\"uri\":\"external.bin\"")),"Invalid");fail("External buffer accepted");}catch(IllegalArgumentException expected){}
    }
    private byte[] triangle(String json){
        byte[] j=json.getBytes(StandardCharsets.UTF_8);int padded=(j.length+3)&~3;ByteBuffer b=ByteBuffer.allocate(12+8+padded+8+44).order(ByteOrder.LITTLE_ENDIAN);
        b.putInt(0x46546c67).putInt(2).putInt(b.capacity()).putInt(padded).putInt(0x4e4f534a).put(j);while(b.position()<20+padded)b.put((byte)32);
        b.putInt(44).putInt(0x004e4942);for(float x:new float[]{0,0,0,1,0,0,0,1,0})b.putFloat(x);b.putShort((short)0).putShort((short)1).putShort((short)2).putShort((short)0);return b.array();
    }
}
