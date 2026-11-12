#include "RegisterFeatures.h"
extern "C" void ShimRegisterFeatures();
void RegisterFeatures()
{
    ShimRegisterFeatures();
}
