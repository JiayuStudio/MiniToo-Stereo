package studio.jiayu.minitoo.stereopair;

import java.util.Random;

public final class AcousticsTests {
    private static final short[][] audio=new short[2][90*882];
    private static int checks;
    private static double at(int side,double frame){
        int i=(int)Math.floor(frame);
        return i<0 || i+1>=audio[side].length ? 0 :
                audio[side][i]*(1-(frame-i))+audio[side][i+1]*(frame-i);
    }
    private static short[] simulate(int rate,int delta,double ppm,int mode) {
        Random rng=new Random(22);
        short[] mic=new short[rate*27/10];
        for(int i=0;i<mic.length;i++){
            double t=i*44100./rate/(1+ppm/1e6)-12750;
            double l=at(0,t),r=at(1,t-delta);
            if(mode==1) r=0;
            if(mode==2) l=0;
            if(mode==3) r=l=0;
            if(mode==4) l+=at(0,t-800);
            if(mode==5) r=at(1,t-delta-(t>57000?147:0));
            if(mode==6) l=r=0;
            if(mode==7) {l*=.002; r*=.002;}
            if(mode==8) r+=at(1,t-delta-1450);
            mic[i]=(short)Math.round((l*.5+r*.32)+(mode==6?0:rng.nextGaussian()*26));
        }
        return mic;
    }
    private static void verify(short[] data,int rate,int expected){
        int got=Acoustics.measure(data,rate);
        if((expected==Integer.MIN_VALUE && got!=expected) || Math.abs((long)got-expected)>5)
            throw new AssertionError("case "+checks+" expected "+expected+" got "+got);
        checks++;
    }
    public static void main(String[] args){
        for(int k=0;k<90;k++) {
            byte[] b=Acoustics.frame(k);
            if(b.length!=3528) throw new AssertionError();
            for(int n=0;n<882;n++) for(int s=0;s<2;s++) {
                int p=4*n+2*s;
                short value=(short)((b[p]&255)|(b[p+1]<<8));
                if(Math.abs(value)>1180 || (k<17 && value!=0)) throw new AssertionError();
                audio[s][882*k+n]=value;
            }
        }
        for(int rate:new int[]{44100,48000}){
            for(int delta:new int[]{-5820,-321,0,441,5800}) verify(simulate(rate,delta,0,0),rate,delta);
            verify(simulate(rate,458,350,0),rate,458);
            verify(simulate(rate,-458,-350,0),rate,-458);
            verify(simulate(rate,67,2700,0),rate,Integer.MIN_VALUE);
            for(int mode=1;mode<=8;mode++)
                verify(simulate(rate,345,0,mode),rate,Integer.MIN_VALUE);
            verify(simulate(rate,-7600,0,0),rate,Integer.MIN_VALUE);
            verify(simulate(rate,7600,0,0),rate,Integer.MIN_VALUE);
            short[] clipped=simulate(rate,0,0,0); clipped[32000]=Short.MIN_VALUE;
            verify(clipped,rate,Integer.MIN_VALUE);
        }
        System.out.println("PASS AcousticsTests ("+checks+" synthetic recordings): signed delay, drift, echo, silence, noise, one side and clipping.");
    }
}
