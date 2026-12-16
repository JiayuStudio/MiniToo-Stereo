package studio.jiayu.minitoo.stereopair;

import java.util.Arrays;

/** Identical, non-periodically spaced chirps. Estimate each route in the same microphone trace. */
final class Acoustics {
    static final int INVALID = Integer.MIN_VALUE;
    private static final int[][] START = {{350,1159,1363},{651,843,1697}};
    private static final int LENGTH = 3528; // 80 ms
    private static final short[] REFERENCE = new short[LENGTH];
    static {
        for(int i=0;i<LENGTH;i++) REFERENCE[i]=(short)Math.round(1180*sweep(i/44100.0));
    }
    private static double sweep(double t) {
        if(t<0 || t>=.08) return 0;
        double ramp=Math.min(1,Math.min(t,.08-t)/.01);
        return (.5-.5*Math.cos(Math.PI*ramp))*Math.sin(2*Math.PI*t*(900+30000*t));
    }
    private static int start(int s,int j){return (int)Math.round(44.1*START[s][j]);}
    static byte[] frame(int index) {
        byte[] out=new byte[3528];
        int first=index*882;
        for(int s=0;s<2;s++) for(int j=0;j<3;j++) {
            int rel=start(s,j)-first;
            for(int p=Math.max(rel,0);p<Math.min(882,rel+LENGTH);p++) {
                short x=REFERENCE[p-rel];
                out[4*p+2*s]=(byte)x; out[4*p+2*s+1]=(byte)(x>>8);
            }
        }
        return out;
    }
    private static int peak(double[] score,int center,int radius){
        int best=-1;
        for(int i=Math.max(1,center-radius);i<=Math.min(score.length-2,center+radius);i++)
            if(best<0 || score[i]>score[best]) best=i;
        return best;
    }
    private static double[] train(double[] score,int side,double rate) {
        int tolerance=(int)Math.ceil(rate*.0025), separation=(int)Math.ceil(rate*.0015);
        int[] best=null;
        double strength=0, other=0;
        for(int i=1;i<score.length-1;i++){
            if(score[i]<.20 || score[i]<score[i-1] || score[i]<=score[i+1]) continue;
            int[] p={i,0,0};
            double min=score[i],sum=min;
            for(int j=1;j<3;j++){
                int center=i+(int)Math.round((start(side,j)-start(side,0))*rate/44100.);
                p[j]=peak(score,center,tolerance);
                if(p[j]<0 || score[p[j]]<.20){ min=0; break; }
                min=Math.min(min,score[p[j]]); sum+=score[p[j]];
            }
            if(min==0) continue;
            double quality=.5*(min+sum/3);
            boolean distinct=best!=null && Math.abs(best[0]-i)>separation;
            if(quality>strength) {
                if(distinct) other=Math.max(other,strength);
                strength=quality; best=p;
            } else if(distinct) other=Math.max(other,quality);
        }
        if(best==null || other>.75*strength) return null;
        double[] residual=new double[3];
        for(int j=0;j<3;j++){
            int p=best[j], span=(int)(.086*rate);
            for(int k=Math.max(0,p-span);k<=Math.min(score.length-1,p+span);k++)
                if(Math.abs(k-p)>separation && score[k]>.72*score[p]) return null;
            residual[j]=p*44100./rate-start(side,j);
        }
        return residual;
    }

    /** Normalized matched filter on a decimated grid. No retained microphone state. */
    static int measure(short[] samples,int hz){
        if(samples==null || (hz!=48000 && hz!=44100) ||
                samples.length<2*hz || samples.length>4*hz) return INVALID;
        int n=samples.length/3, length=(int)Math.round(hz*.08/3);
        double rate=hz/3.;
        double[] mic=new double[n], ref=new double[length], score=new double[n-length+1];
        try {
            double mean=0, energy=0;
            for(int i=0;i<n;i++) {
                int k=i*3;
                for(int j=k;j<k+3;j++) if(Math.abs((int)samples[j])>=32760) return INVALID;
                double x=(samples[k]+samples[k+1]+samples[k+2])/3.;
                mic[i]=x-mean; mean+=.15*mic[i];
            }
            mean=0;
            for(int i=0;i<length;i++) {
                double x=sweep(i/rate);
                ref[i]=x-mean; mean+=.15*ref[i]; energy+=ref[i]*ref[i];
            }
            double local=0;
            for(int i=0;i<length-1;i++) local+=mic[i]*mic[i];
            for(int i=0;i<score.length;i++){
                if((i&255)==0 && Thread.currentThread().isInterrupted()) return INVALID;
                double x=mic[i+length-1];
                local+=x*x;
                if(local>length*16.) {
                    double dot=0;
                    for(int k=0;k<length;k++) dot+=mic[i+k]*ref[k];
                    score[i]=Math.abs(dot)/Math.sqrt(energy*local);
                }
                local-=mic[i]*mic[i];
            }
            double[][] delays={train(score,0,rate),train(score,1,rate)};
            if(delays[0]==null || delays[1]==null) return INVALID;
            double[] meanDelay=new double[2], meanTime=new double[2];
            double cov=0,var=0;
            for(int s=0;s<2;s++){
                for(int j=0;j<3;j++){
                    meanDelay[s]+=delays[s][j]/3;
                    meanTime[s]+=start(s,j)/3.;
                }
                for(int j=0;j<3;j++){
                    double dt=start(s,j)-meanTime[s];
                    cov+=dt*(delays[s][j]-meanDelay[s]); var+=dt*dt;
                }
            }
            double drift=cov/var;
            if(Math.abs(drift)>.001) return INVALID;
            for(int s=0;s<2;s++) for(int j=0;j<3;j++)
                if(Math.abs(delays[s][j]-meanDelay[s]-drift*(start(s,j)-meanTime[s]))>22) return INVALID;
            double delta=(meanDelay[1]-meanDelay[0]-drift*(meanTime[1]-meanTime[0]))/(1+drift);
            return Math.abs(delta)<=6615 ? (int)Math.round(delta) : INVALID;
        } finally {
            Arrays.fill(mic,0); Arrays.fill(score,0);
        }
    }
}
