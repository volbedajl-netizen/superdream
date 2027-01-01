package org.personal.gameconsole.android;

final class HostLogicTest {
    private static void require(boolean b, String message) { if (!b) throw new AssertionError(message); }
    public static void main(String[] args) {
        require(CheatCodes.normalize("01234567 89ab",1).equals("01234567 89AB"), "CodeBreaker normalization");
        require(CheatCodes.normalize("0123456789abcdef;fedcba9876543210",2).equals("01234567 89ABCDEF\nFEDCBA98 76543210"), "Multi-line group");
        try { CheatCodes.normalize("not a code",0); throw new AssertionError("invalid code accepted"); }
        catch (IllegalArgumentException expected) { }
        PlaybackClock clock = new PlaybackClock();
        long base=1_000_000_000L;
        require(clock.due(base,60,1)==1,"initial frame");
        int normal=0;
        for(int i=1;i<=60;i++)normal+=clock.due(base+i*1_000_000_000L/60,60,1);
        require(normal>=59&&normal<=60,"normal cadence");
        clock.reset();clock.due(base,60,4);int fast=0;
        for(int i=1;i<=60;i++)fast+=clock.due(base+i*1_000_000_000L/60,60,4);
        require(fast>=239&&fast<=240,"4x cadence");
        require(clock.due(base+9_000_000_000L,60,4)<=8,"bounded stall recovery");
        System.out.println("Host logic checks passed");
    }
}
