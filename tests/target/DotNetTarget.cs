// .NET Framework process for the live tests of the .NET collectors: compiled by the test with csc for
// x86 and x64. Writes "ready <pointer size>" to the file given as first argument, then calls
// Player.Hit ten times a second. Ends by itself after two minutes.
using System;
using System.IO;
using System.Runtime.CompilerServices;
using System.Threading;

namespace RageTarget
{
    public class Player
    {
        public static Player Instance;
        public int Health = 100;
        public int Ammo = 1234;

        [MethodImpl(MethodImplOptions.NoInlining)]
        public int Hit(int damage)
        {
            Health -= damage;
            return Health;
        }
    }

    public static class Program
    {
        public static void Main(string[] args)
        {
            Player.Instance = new Player();
            Player.Instance.Hit(0);
            File.WriteAllText(args[0], "ready " + IntPtr.Size);
            for (int i = 0; i < 1200; i++)
            {
                Player.Instance.Hit(0);
                Thread.Sleep(100);
            }
        }
    }
}
