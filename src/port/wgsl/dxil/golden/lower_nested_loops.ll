; entry main (compute)
define void @main() {
bb0:
  br label bb1
bb1:
  %0 = phi i32 [ 0, bb0 ], [ %19, bb15 ]
  %1 = phi i32 [ 0, bb0 ], [ %18, bb15 ]
  %2 = icmp ult i32 %0, 0
  %3 = xor i1 %2, true
  br i1 %3, label bb2, label bb3
bb2:
  br label bb16
bb3:
  br label bb4
bb4:
  %4 = phi i32 [ 0, bb3 ], [ %15, bb11 ]
  %5 = phi i32 [ %1, bb3 ], [ %14, bb11 ]
  %6 = icmp ult i32 %4, 0
  %7 = xor i1 %6, true
  br i1 %7, label bb5, label bb6
bb5:
  br label bb12
bb6:
  %8 = icmp eq i32 %4, 2
  br i1 %8, label bb7, label bb8
bb7:
  br label bb12
bb8:
  %9 = icmp eq i32 %0, 1
  br i1 %9, label bb9, label bb10
bb9:
  br label bb11
bb10:
  %10 = mul i32 10, %0
  %11 = add i32 %10, %4
  %12 = add i32 %11, 1
  %13 = add i32 %5, %12
  br label bb11
bb11:
  %14 = phi i32 [ %5, bb9 ], [ %13, bb10 ]
  %15 = add i32 %4, 1
  br label bb4
bb12:
  %16 = icmp eq i32 %0, 2
  br i1 %16, label bb13, label bb14
bb13:
  br label bb15
bb14:
  %17 = add i32 %5, 1000
  br label bb15
bb15:
  %18 = phi i32 [ %5, bb13 ], [ %17, bb14 ]
  %19 = add i32 %0, 1
  br label bb1
bb16:
  ret void
}


!dx.version = !{!2}
!dx.valver = !{!4}
!dx.shaderModel = !{!7}
!dx.entryPoints = !{!13}
!0 = i32 1
!1 = i32 0
!2 = !{!0, !1}
!3 = i32 10
!4 = !{!0, !3}
!5 = !"cs"
!6 = i32 6
!7 = !{!5, !6, !1}
!8 = i32 4
!9 = !{!0, !0, !0}
!10 = !{!8, !9}
!11 = void ()* @main
!12 = !"main"
!13 = !{!11, !12, null, null, !10}
