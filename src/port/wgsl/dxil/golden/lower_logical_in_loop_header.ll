; entry main (compute)
define void @main() {
bb0:
  br label bb1
bb1:
  %0 = phi i32 [ 0, bb0 ], [ %15, bb8 ]
  %1 = phi i32 [ 0, bb0 ], [ %11, bb8 ]
  %2 = phi i32 [ 0, bb0 ], [ %8, bb8 ]
  %3 = icmp ult i32 %0, 0
  br i1 %3, label bb2, label bb3
bb2:
  %4 = add i32 %1, 1
  br label bb3
bb3:
  %5 = phi i1 [ %3, bb1 ], [ true, bb2 ]
  %6 = phi i32 [ %1, bb1 ], [ %4, bb2 ]
  %7 = xor i1 %5, true
  br i1 %7, label bb4, label bb5
bb4:
  br label bb9
bb5:
  %8 = add i32 %2, 1
  br label bb6
bb6:
  %9 = add i32 %0, 1
  %10 = add i32 %0, 2
  %11 = add i32 %6, 1
  %12 = xor i1 false, true
  br i1 %12, label bb7, label bb8
bb7:
  %13 = icmp ugt i32 %0, 0
  br label bb8
bb8:
  %14 = phi i1 [ false, bb6 ], [ %13, bb7 ]
  %15 = select i1 %14, i32 %10, i32 %9
  br label bb1
bb9:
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
