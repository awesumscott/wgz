; entry main (compute)
define void @main() {
bb0:
  br label bb1
bb1:
  %0 = phi i32 [ 0, bb0 ], [ %8, bb8 ]
  %1 = phi i32 [ 0, bb0 ], [ %7, bb8 ]
  %2 = icmp ult i32 %0, 0
  %3 = xor i1 %2, true
  br i1 %3, label bb2, label bb3
bb2:
  br label bb9
bb3:
  %4 = icmp eq i32 %0, 3
  br i1 %4, label bb4, label bb5
bb4:
  br label bb8
bb5:
  %5 = icmp ugt i32 %1, 100
  br i1 %5, label bb6, label bb7
bb6:
  br label bb9
bb7:
  %6 = add i32 %1, %0
  br label bb8
bb8:
  %7 = phi i32 [ %1, bb4 ], [ %6, bb7 ]
  %8 = add i32 %0, 1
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
