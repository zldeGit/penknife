using System;
using System.Collections.Generic;
using System.Runtime.InteropServices;
using System.Threading;
using System.Threading.Tasks;
using UIAutomationClient;

namespace Toolbox
{
    /// 向别的应用询问界面信息，用的是系统的"界面自动化"接口，不需要授权。
    /// 全部在一条单独的线程上做：对方卡住时只会卡住这条线程，超时后界面照常走。
    public static class Uia
    {
        private static readonly object gate = new object();
        private static readonly Queue<Action> queue = new Queue<Action>();
        private static Thread worker;
        private static IUIAutomation2 automation;

        public static Task<T> Run<T>(Func<IUIAutomation2, T> work, int timeoutMs, T fallback)
        {
            var source = new TaskCompletionSource<T>(TaskCreationOptions.RunContinuationsAsynchronously);
            lock (gate)
            {
                if (worker == null)
                {
                    worker = new Thread(Loop) { IsBackground = true, Name = "界面信息" };
                    worker.SetApartmentState(ApartmentState.MTA);
                    worker.Start();
                }
                queue.Enqueue(() =>
                {
                    // 排队期间已经超时的就不用做了。
                    if (source.Task.IsCompleted) return;
                    try { source.TrySetResult(work(automation)); }
                    catch (Exception e)
                    {
                        if (!(e is COMException || e is TimeoutException || e is InvalidOperationException || e is ArgumentException || e is UnauthorizedAccessException))
                            Log.Info("查询界面信息出错：" + e.Message);
                        source.TrySetResult(fallback);
                    }
                });
                Monitor.Pulse(gate);
            }
            Task.Delay(timeoutMs).ContinueWith(_ => source.TrySetResult(fallback));
            return source.Task;
        }

        private static void Loop()
        {
            automation = (IUIAutomation2)new CUIAutomation8();
            automation.ConnectionTimeout = 400;
            automation.TransactionTimeout = 400;
            while (true)
            {
                Action job;
                lock (gate)
                {
                    while (queue.Count == 0) Monitor.Wait(gate);
                    job = queue.Dequeue();
                }
                job();
            }
        }
    }
}
