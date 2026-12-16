package studio.jiayu.minitoo.stereopair;

class StereoDelayTests {
    public static void main(String[] args)throws Exception{
        StereoDelay d=new StereoDelay();
        byte[][] out=new byte[2][3528];
        for(int frames:new int[]{0,1,-1,441,-639,882,1323,-6615,6615}){
            d.reset(frames);
            for(int n=0;n<15;n++){
                byte[] src=new byte[3528];
                if(n==0){src[0]=73;src[2]=-5;src[3]=-1;}
                d.process(src,out);
                for(int i=0;i<882;i++){
                    int f=n*882+i;
                    for(int k:new int[]{0,2}){
                        assert out[0][4*i+k]==(f==Math.max(0,frames)?73:0);
                        assert out[0][4*i+k+1]==0;
                        assert out[1][4*i+k]==(f==Math.max(0,-frames)?-5:0);
                        assert out[1][4*i+k+1]==(f==Math.max(0,-frames)?-1:0);
                    }
                }
            }
        }
        for(int rate:new int[]{8000,44100,48000,96000}){
            int[] count={0};
            LocalPcm.Converter c=new LocalPcm.Converter(rate,data->{
                assert data.length==3528;
                assert data[0]==1 && data[2]==-2;
                count[0]++;
            });
            for(int n=0;n<rate;n++)c.sample(1,-2);
            c.finish(); assert count[0]==50;
        }
        System.out.println("PASS acoustic delay signs, wrap, channel isolation, 0-150 ms and 8-96 kHz PCM");
    }
}
