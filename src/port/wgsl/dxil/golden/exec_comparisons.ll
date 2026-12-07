; entry main (compute)
define void @main() {
bb0:
  %0 = icmp slt i32 0, 0
  %1 = icmp sle i32 0, 0
  %2 = icmp sgt i32 0, 0
  %3 = icmp sge i32 0, 0
  %4 = icmp eq i32 0, 0
  %5 = icmp ne i32 0, 0
  %6 = icmp ult i32 0, 0
  %7 = icmp ule i32 0, 0
  %8 = icmp ugt i32 0, 0
  %9 = icmp uge i32 0, 0
  %10 = icmp eq i32 0, 0
  %11 = icmp ne i32 0, 0
  %12 = fcmp olt float 0, 0
  %13 = fcmp ole float 0, 0
  %14 = fcmp ogt float 0, 0
  %15 = fcmp oge float 0, 0
  %16 = fcmp oeq float 0, 0
  %17 = fcmp une float 0, 0
  %18 = icmp eq i1 false, false
  %19 = icmp ne i1 false, false
  %20 = icmp slt i32 0, 0
  %21 = icmp slt i32 0, 0
  %22 = icmp slt i32 0, 0
  %23 = icmp uge i32 0, 0
  %24 = icmp uge i32 0, 0
  %25 = fcmp oeq float 0, 0
  %26 = fcmp oeq float 0, 0
  %27 = icmp ne i1 false, false
  %28 = icmp ne i1 false, false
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
