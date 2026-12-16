package studio.jiayu.minitoo.stereopair;

import java.util.Arrays;

/** Frame counts share Android's monotonic timestamp epoch. Positive means L is early. */
final class PairClock {
    private final long[] skew = new long[5];
    private int count;
    private long lastL=-1,lastR=-1;
    boolean add(long lf,long ln,long rf,long rn,long now) {
        if(lf<=lastL || rf<=lastR || ln<=0 || rn<=0 ||
            Math.abs(ln-now)>600_000_000L || Math.abs(rn-now)>600_000_000L) return false;
        long frames=lf-rf+Math.round((rn-ln)*0.0000441);
        if(Math.abs(frames)>8820) return false;
        lastL=lf; lastR=rf; skew[count++%5]=frames; return true;
    }
    int estimate(){
        if(count<3) return Integer.MIN_VALUE;
        long[] a=Arrays.copyOf(skew,Math.min(count,5));
        Arrays.sort(a);
        if(a[a.length-1]-a[0]>88) return Integer.MIN_VALUE;
        return (int)a[a.length/2];
    }
    static void split(byte[] src,byte[] left,byte[] right){
        for(int i=0;i<src.length;i+=4){
            left[i]=left[i+2]=src[i]; left[i+1]=left[i+3]=src[i+1];
            right[i]=right[i+2]=src[i+2]; right[i+1]=right[i+3]=src[i+3];
        }
    }
}
