import React from 'react'
import { DevSettings, I18nManager, ScrollView, Text } from 'react-native'
import { NavigationContainer } from '@react-navigation/native'
import { createNativeStackNavigator } from '@react-navigation/native-stack'
import { useNavigation } from '@react-navigation/native'
import { Btn, Card, Row, styles } from './harness'
import { DemoScreen } from './screens/DemoScreen'
import { FeaturesScreen } from './screens/FeaturesScreen'
import { ParityScreen } from './screens/ParityScreen'
import { FormSheetScreen, NavAScreen, NavBScreen } from './screens/NavigationScreens'
import { StateChangeScreen } from './screens/StateChangeScreen'
import { KeyboardControllerScreen } from './screens/KeyboardControllerScreen'
import { ViewPropsReproScreen } from './screens/ViewPropsRepro'
import { RtlScreen } from './screens/RtlScreen'
import { RecycleCheckScreen } from './screens/RecycleCheckScreen'
import { NumberStressScreen, type NumberStressMode } from './screens/NumberStressScreen'
import { MoneyFormatScreen } from './screens/MoneyFormatScreen'
import { SavingsDialScreen } from './screens/SavingsDialScreen'
import { HomeBalanceScreen } from './screens/HomeBalanceScreen'
import { UnoAmountPickerScreen, UnoMaskedInputsScreen } from './screens/UnoScreens'
import { PagerFieldsScreen } from './screens/PagerFieldsScreen'
import {
  FlowAmountScreen,
  FlowEmailScreen,
  FlowFormScreen,
  FlowSheetScreen,
  type Impl,
} from './screens/KeyboardFlow'
import { LabDetailScreen, LabFormScreen, LabSearchScreen } from './screens/InputLab'
import { LabMotionScreen, LabRowsScreen, LabSheetScreen, LabStepScreen, LabStepsScreen } from './screens/InputLabMotion'

export type RootStackParamList = {
  Home: undefined
  Demo: undefined
  Features: undefined
  Parity: undefined
  NavA: undefined
  NavB: { kind: 'morph' | 'rn' }
  Sheet: { kind: 'morph' | 'rn'; autoFocus?: boolean }
  StateChange: undefined
  KeyboardController: undefined
  FlowEmail: { impl: Impl }
  FlowAmount: { impl: Impl }
  FlowForm: { impl: Impl }
  FlowSheet: { impl: Impl }
  ViewPropsRepro: undefined
  Rtl: undefined
  RecycleCheck: undefined
  NumberStress: { mode?: NumberStressMode } | undefined
  MoneyFormat: undefined
  SavingsDial: undefined
  HomeBalance: { hidden?: boolean; autorun?: boolean; transition?: 'roll' | 'numeric' } | undefined
  UnoAmountPicker: undefined
  UnoMaskedInputs: undefined
  PagerFields: { impl?: 'ours' | 'rn' } | undefined
  LabSearch: { impl: Impl }
  LabForm: { impl: Impl }
  LabDetail: { title: string }
  LabMotion: { impl: Impl; cta?: 'sticky' | 'morph'; autorun?: boolean }
  LabStep: { impl: Impl }
  LabSheet: { impl: Impl }
  LabRows: { impl: Impl }
  LabSteps: { impl: Impl; autoFocus?: boolean; autorun?: boolean }
}

const Stack = createNativeStackNavigator<RootStackParamList>()

/**
 * iOS: drop the keyboard the moment a swipe-back starts, the way Notes and
 * Messages do. UIKit keeps it up until the pop finishes; react-navigation
 * forwards this to react-native-screens' `hideKeyboardOnSwipe`.
 */
const STACK_OPTIONS = { keyboardHandlingEnabled: true }

/**
 * The four onboarding steps share their chrome: no title (the progress rail on
 * the screen says which step you are on), a hairline-free header that blends
 * into the page, and a back chevron with no label to compete with the headline.
 */
const FLOW_STEP = {
  title: '',
  headerBackButtonDisplayMode: 'minimal' as const,
  headerShadowVisible: false,
  headerStyle: { backgroundColor: '#F7F8FA' },
  headerTintColor: '#39414E',
}

function HomeScreen() {
  const nav = useNavigation<any>()
  // For a device nothing can tap on: `globalThis.__lab.run('morph')` from the
  // debugger opens the motion lab and runs its keyboard script.
  ;(globalThis as any).__lab = {
    run: (cta: 'sticky' | 'morph' = 'sticky', impl: Impl = 'ours') => nav.push('LabMotion', { impl, cta, autorun: true }),
    go: (name: keyof RootStackParamList, params?: object) => nav.navigate(name, params),
    steps: (autoFocus = false, impl: Impl = 'ours') => nav.push('LabSteps', { impl, autoFocus, autorun: true }),
  }
  return (
    <ScrollView style={styles.screen} contentContainerStyle={styles.content}>
      <Card title="New in 0.3.1" hint="Signs, styled cents, clocks, compact figures, continuous rolls, native digits, animation events and NitroText.">
        <Row><Btn testID="home-features" tone="primary" title="Open the 0.3.1 features" onPress={() => nav.navigate('Features')} /></Row>
      </Card>
      <Card title="Reflowing NitroInput vs TextInput" hint="Each screen puts the two components side by side under the same conditions.">
        <Row>
          <Btn testID="home-parity" tone="primary" title="Parity / all callbacks" onPress={() => nav.navigate('Parity')} />
          <Btn testID="home-nav" tone="primary" title="Two-screen routing" onPress={() => nav.navigate('NavA')} />
          <Btn testID="home-state" tone="primary" title="In-screen state change" onPress={() => nav.navigate('StateChange')} />
          <Btn testID="home-kc" tone="primary" title="keyboard-controller" onPress={() => nav.navigate('KeyboardController')} />
        </Row>
      </Card>
      <Card
        title="Keyboard flow"
        hint="Four screens end to end — email, amount, a six-field form, then a search sheet. A run is built entirely from one component, so the keyboard behaviour you feel is that component's."
      >
        <Row>
          <Btn testID="home-repro" title="Nitro view props (Android)" onPress={() => nav.navigate('ViewPropsRepro')} />
          <Btn testID="home-flow-ours" tone="primary" title="Run flow (NitroInput)" onPress={() => nav.navigate('FlowEmail', { impl: 'ours' })} />
          <Btn testID="home-flow-rn" tone="primary" title="Run flow (RN TextInput)" onPress={() => nav.navigate('FlowEmail', { impl: 'rn' })} />
        </Row>
      </Card>
      <Card
        title="Input lab"
        hint="The flows of the platform apps: a search over a list, a form chained with Next, a push while a field has the keyboard. The status line says which field has focus and whether the keyboard is up."
      >
        <Row>
          <Btn testID="home-lab-search-ours" tone="primary" title="Search list (NitroInput)" onPress={() => nav.navigate('LabSearch', { impl: 'ours' })} />
          <Btn testID="home-lab-search-rn" title="Search list (TextInput)" onPress={() => nav.navigate('LabSearch', { impl: 'rn' })} />
        </Row>
        <Row>
          <Btn testID="home-lab-form-ours" tone="primary" title="Form (NitroInput)" onPress={() => nav.navigate('LabForm', { impl: 'ours' })} />
          <Btn testID="home-lab-form-rn" title="Form (TextInput)" onPress={() => nav.navigate('LabForm', { impl: 'rn' })} />
        </Row>
        <Row>
          <Btn testID="home-lab-motion-ours" tone="primary" title="Motion (NitroInput)" onPress={() => nav.navigate('LabMotion', { impl: 'ours' })} />
          <Btn testID="home-lab-motion-rn" title="Motion (TextInput)" onPress={() => nav.navigate('LabMotion', { impl: 'rn' })} />
        </Row>
        <Row>
          <Btn testID="home-lab-morph-ours" tone="primary" title="Morphing CTA (NitroInput)" onPress={() => nav.navigate('LabMotion', { impl: 'ours', cta: 'morph' })} />
          <Btn testID="home-lab-morph-rn" title="Morphing CTA (TextInput)" onPress={() => nav.navigate('LabMotion', { impl: 'rn', cta: 'morph' })} />
        </Row>
        <Row>
          <Btn testID="home-lab-steps" tone="primary" title="Questionnaire, as Uno (no autoFocus)" onPress={() => nav.navigate('LabSteps', { impl: 'ours' })} />
          <Btn testID="home-lab-steps-af" title="Questionnaire, autoFocus" onPress={() => nav.navigate('LabSteps', { impl: 'ours', autoFocus: true })} />
        </Row>
      </Card>
      <Card
        title="Layout direction"
        hint={`The app is ${I18nManager.isRTL ? 'right-to-left' : 'left-to-right'}. Flipping it reloads the bundle; on iOS the new direction may need the app relaunched.`}
      >
        <Row>
          <Btn testID="home-rtl" tone="primary" title="Alignment, affixes, frame" onPress={() => nav.navigate('Rtl')} />
          <Btn
            testID="home-rtl-toggle"
            title={I18nManager.isRTL ? 'Switch to left-to-right' : 'Switch to right-to-left'}
            onPress={() => {
              I18nManager.allowRTL(true)
              I18nManager.forceRTL(!I18nManager.isRTL)
              DevSettings.reload()
            }}
          />
        </Row>
      </Card>
      <Card title="Form sheets" hint="react-navigation native-stack `presentation: 'formSheet'`, with detents.">
        <Row>
          <Btn testID="home-sheet-morph" title="Sheet (morph, autoFocus)" onPress={() => nav.navigate('Sheet', { kind: 'morph', autoFocus: true })} />
          <Btn testID="home-sheet-rn" title="Sheet (rn, autoFocus)" onPress={() => nav.navigate('Sheet', { kind: 'rn', autoFocus: true })} />
        </Row>
        <Row>
          <Btn testID="home-sheet-morph-manual" title="Sheet (morph, manual)" onPress={() => nav.navigate('Sheet', { kind: 'morph', autoFocus: false })} />
          <Btn testID="home-sheet-rn-manual" title="Sheet (rn, manual)" onPress={() => nav.navigate('Sheet', { kind: 'rn', autoFocus: false })} />
        </Row>
      </Card>
      <Card title="NitroNumber" hint="The benchmarks against other libraries live in the bench app (bench/).">
        <Row><Btn testID="home-money-format" tone="primary" title="Money: bigint, stripIfInteger, halfEven" onPress={() => nav.navigate('MoneyFormat')} /></Row>
        <Row><Btn testID="home-recycle" title="Recycle check (400-row lists)" onPress={() => nav.navigate('RecycleCheck')} /></Row>
        <Row><Btn testID="home-number-stress" title="Memory stress (churn, many typographies)" onPress={() => nav.navigate('NumberStress')} /></Row>
        <Row><Btn testID="home-balance" tone="primary" title="Home balance: hide, switch currency" onPress={() => nav.navigate('HomeBalance')} /></Row>
        <Row><Btn testID="home-savings-dial" tone="primary" title="Savings dial (Uno), to zero" onPress={() => nav.navigate('SavingsDial')} /></Row>
        <Row><Btn testID="home-uno-amount" tone="primary" title="Uno: amount picker, custom amount" onPress={() => nav.navigate('UnoAmountPicker')} /></Row>
        <Row><Btn testID="home-uno-masks" tone="primary" title="Uno: masked inputs" onPress={() => nav.navigate('UnoMaskedInputs')} /></Row>
        <Row>
          <Btn testID="home-pager-fields" title="Fields in a pager (touch hand-off)" onPress={() => nav.navigate('PagerFields', { impl: 'ours' })} />
          <Btn testID="home-pager-fields-rn" title="Same, RN TextInput" onPress={() => nav.navigate('PagerFields', { impl: 'rn' })} />
        </Row>
      </Card>
      <Card title="Original demo" hint="The NitroNumber and reflowing input showcases, and the edge cases.">
        <Row><Btn testID="home-demo" title="Open demo" onPress={() => nav.navigate('Demo')} /></Row>
      </Card>
      <Text style={styles.cardHint}>Screens are driven by testID; see HANDOFF.md.</Text>
    </ScrollView>
  )
}


export function RootNavigator() {
  return (
    <NavigationContainer>
      <Stack.Navigator screenOptions={STACK_OPTIONS}>
        <Stack.Screen name="Home" component={HomeScreen} options={{ title: 'Input parity' }} />
        <Stack.Screen name="Parity" component={ParityScreen} options={{ title: 'Parity' }} />
        <Stack.Screen name="NavA" component={NavAScreen} options={{ title: 'Screen A' }} />
        <Stack.Screen name="NavB" component={NavBScreen} options={{ title: 'Screen B' }} />
        <Stack.Screen name="StateChange" component={StateChangeScreen} options={{ title: 'State change' }} />
        <Stack.Screen name="KeyboardController" component={KeyboardControllerScreen} options={{ title: 'keyboard-controller' }} />
        <Stack.Screen name="FlowEmail" component={FlowEmailScreen} options={FLOW_STEP} />
        <Stack.Screen name="FlowAmount" component={FlowAmountScreen} options={FLOW_STEP} />
        <Stack.Screen name="FlowForm" component={FlowFormScreen} options={FLOW_STEP} />
        <Stack.Screen name="Demo" component={DemoScreen} options={{ title: 'Demo' }} />
        <Stack.Screen name="Features" component={FeaturesScreen} options={{ title: 'New in 0.3.1' }} />
        <Stack.Screen name="ViewPropsRepro" component={ViewPropsReproScreen} options={{ title: 'View props' }} />
        <Stack.Screen name="Rtl" component={RtlScreen} options={{ title: 'Right-to-left' }} />
        <Stack.Screen name="MoneyFormat" component={MoneyFormatScreen} options={{ title: 'Money format' }} />
        <Stack.Screen name="SavingsDial" component={SavingsDialScreen} options={{ title: 'Savings dial', gestureEnabled: false }} />
        <Stack.Screen name="HomeBalance" component={HomeBalanceScreen} options={{ title: 'Home balance' }} />
        <Stack.Screen name="UnoAmountPicker" component={UnoAmountPickerScreen} options={{ title: 'Pay credit' }} />
        <Stack.Screen name="UnoMaskedInputs" component={UnoMaskedInputsScreen} options={{ title: 'Masked inputs' }} />
        <Stack.Screen name="PagerFields" component={PagerFieldsScreen} options={{ title: 'Fields in a pager' }} />
        <Stack.Screen name="RecycleCheck" component={RecycleCheckScreen} options={{ title: 'Recycle check' }} />
        <Stack.Screen name="NumberStress" options={{ title: 'Memory stress' }}>
          {({ route }) => <NumberStressScreen mode={route.params?.mode} />}
        </Stack.Screen>
        <Stack.Screen name="LabSearch" component={LabSearchScreen} options={{ title: 'Search list', keyboardHandlingEnabled: false }} />
        <Stack.Screen name="LabForm" component={LabFormScreen} options={{ title: 'Form', keyboardHandlingEnabled: false }} />
        <Stack.Screen name="LabDetail" component={LabDetailScreen} options={{ title: 'Detail' }} />
        <Stack.Screen name="LabMotion" component={LabMotionScreen} options={{ title: 'Motion', keyboardHandlingEnabled: false }} />
        <Stack.Screen name="LabStep" component={LabStepScreen} options={{ title: 'Next step', keyboardHandlingEnabled: false }} />
        <Stack.Screen name="LabRows" component={LabRowsScreen} options={{ title: 'Rows', keyboardHandlingEnabled: false }} />
        <Stack.Screen name="LabSteps" component={LabStepsScreen} options={{ title: 'Questionnaire', keyboardHandlingEnabled: false }} />
        <Stack.Screen
          name="LabSheet"
          component={LabSheetScreen}
          options={{
            presentation: 'formSheet',
            sheetAllowedDetents: [0.5, 0.95],
            sheetGrabberVisible: true,
            sheetCornerRadius: 20,
            headerShown: false,
            keyboardHandlingEnabled: false,
          }}
        />
        <Stack.Screen
          name="FlowSheet"
          component={FlowSheetScreen}
          options={{
            presentation: 'formSheet',
            sheetAllowedDetents: [0.6, 0.95],
            sheetGrabberVisible: true,
            sheetCornerRadius: 20,
            title: '',
            headerShown: false,
          }}
        />
        <Stack.Screen
          name="Sheet"
          component={FormSheetScreen}
          options={{
            presentation: 'formSheet',
            sheetAllowedDetents: [0.4, 0.9],
            sheetGrabberVisible: true,
            sheetCornerRadius: 20,
            title: 'Form sheet',
          }}
        />
      </Stack.Navigator>
    </NavigationContainer>
  )
}
